import PreconditionKit
import SwiftUI

/// The whole 12 V story as an A4 PDF for a dealer: what the car and the adapter reported and what the owner
/// recorded come first; what the app made of it is kept apart, at the end.
@MainActor
enum DealerReportPDF {
    static let caveat = "Read over the OBD port with a consumer adapter; nothing in the car was changed. Each item says whether the car reported it, the adapter measured it or the owner recorded it. The app's own conclusions are only in the section with that name. They use rules of thumb, not the manufacturer's limits, and aren't a diagnosis. " + TwelveVoltAnalysis.loadTestNote

    /// How far back the readings go, s. Everything else is included however old.
    static let readingsFrom = 60 * 86400.0
    static let readingLimit = 60

    static func make(monitor: TwelveVoltMonitor, make carMake: String, car: String, vin: String?, odometer: String?, demo: Bool) -> URL? {
        let now = Date()
        let log = monitor.log
        let history = Array(monitor.history.filter { now.timeIntervalSince($0.date) < readingsFrom }.suffix(readingLimit))

        var summary: [AnyView] = [AnyView(CarCard(car: car, vin: vin, odometer: odometer))]
        summary.append(AnyView(Card("12 V battery") {
            VStack(alignment: .leading, spacing: 4) {
                if log.batteries.isEmpty { Text("No battery change recorded.") }
                ForEach(log.batteries) { Text("\($0.name), fitted \(stamp($0.date))") }
            }
            .font(.subheadline)
        }))
        summary += pages("Incidents: the car wouldn't start", log.incidents, each: 3) { IncidentLine(incident: $0) }
        summary += log.loadTests.map { t in AnyView(Card("Load test, \(stamp(t.date))") { LoadTestLine(test: t, battery: log.batteryLabel(at: t.date)) }) }

        let codes = monitor.codeHistory
        var reported: [AnyView] = codes.isEmpty
            ? [AnyView(Card("Trouble codes") { Text(log.scans.isEmpty ? "Not read." : "None in any scan kept.").font(.subheadline) })]
            : pages("Trouble codes", codes, each: 5) { CodeHistoryRow(item: $0) }
        if let sample = monitor.latest {
            reported.append(AnyView(Card("Readings at \(stamp(sample.at))") {
                TwelveVoltFigures(sample: sample, portUnsupported: monitor.portUnsupported, calibration: monitor.calibration)
            }))
        }
        reported += pages("Timeline", TimelineEntry.all(history: history, log: log), each: 7) { TimelineLine(entry: $0) }

        var concluded: [AnyView] = [AnyView(Card("What the app concluded") {
            Text("The app's interpretation of the readings, not the car's.").font(.subheadline)
        })]
        if monitor.latest != nil, let analysis = monitor.analysis { concluded.append(AnyView(TwelveVoltVerdictCard(analysis: analysis))) }
        if let words = monitor.learning.words { concluded.append(AnyView(Card("Since the battery was replaced") { Text(words).font(.subheadline) })) }
        concluded += pages("At the time of each reading", Array(history.reversed().prefix(30)), each: 10) { ConclusionLine(snapshot: $0) }

        return ReportPDF.write(
            title: "\(carMake.isEmpty ? "Dealer" : carMake) 12 V report", fileName: "dealer 12 V report", car: car, date: now, caveat: caveat,
            sections: [summary, reported, concluded], demo: demo
        )
    }

    /// Cards short enough to move to the next page whole.
    private static func pages<T: Identifiable, V: View>(_ title: String, _ items: [T], each: Int, @ViewBuilder row: @escaping (T) -> V) -> [AnyView] {
        stride(from: 0, to: items.count, by: each).map { start in
            let part = Array(items[start..<min(start + each, items.count)])
            return AnyView(Card(start == 0 ? title : title + " (continued)") {
                VStack(alignment: .leading, spacing: 8) { ForEach(part) { row($0) } }
            })
        }
    }

    nonisolated static func stamp(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
}

private struct TimelineLine: View {
    let entry: TimelineEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(DealerReportPDF.stamp(entry.date)): \(entry.title)").font(.subheadline.weight(.semibold))
            if !entry.detail.isEmpty { Text(entry.detail).font(.caption) }
            Text(entry.source.words).font(.caption2).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct IncidentLine: View {
    let incident: StartIncident

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(DealerReportPDF.stamp(incident.date) + (incident.addedLater ? " (added later by the owner)" : "")).font(.subheadline.weight(.semibold))
            Group {
                ForEach(Array(incident.readings.prefix(4).enumerated()), id: \.offset) { item in
                    Text("\(item.element.date.formatted(date: .omitted, time: .standard)): \(item.element.words)")
                }
                if incident.readings.isEmpty { Text("Voltage: not recorded.") }
                Text("Last charge: \(incident.lastCharge.map(DealerReportPDF.stamp) ?? "not known"). Last drive: \(incident.lastDrive.map(DealerReportPDF.stamp) ?? "not known").")
                Text("How it ended: \(incident.outcome.words.lowercased()).")
                if let codes = incident.codes {
                    Text("Codes then: " + (codes.isEmpty ? "none" : codes.map(\.displayCode).joined(separator: ", ")) + (incident.silentModules.isEmpty ? "." : ". No answer from \(incident.silentModules.joined(separator: ", "))."))
                } else {
                    Text("Codes: not read at the time.")
                }
                if !incident.notes.isEmpty { Text("Notes: \(incident.notes)") }
            }
            .font(.caption)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct LoadTestLine: View {
    let test: LoadTest
    let battery: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tester's result: \(test.verdict.words)").font(.subheadline.weight(.semibold))
            Text(test.figures).font(.subheadline)
            Text([battery, test.offCar ? "Tested off the car" : "Tested on the car", "Recorded by the owner"].compactMap { $0 }.joined(separator: ". ") + ".").font(.caption)
            Text(LoadTest.note).font(.caption).foregroundStyle(.secondary)
            if let image = TwelveVoltLogStore.photo(test.photo) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 260, maxHeight: 220)
            }
        }
    }
}

private struct ConclusionLine: View {
    let snapshot: TwelveVoltSnapshot

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(DealerReportPDF.stamp(snapshot.date))
            Spacer()
            Text(snapshot.power.words).foregroundStyle(.secondary)
            Spacer()
            Text(snapshot.shownVerdict.short)
        }
        .font(.caption)
    }
}

struct DealerReportSheet: View {
    @Environment(OBDService.self) private var obd
    @Environment(Preferences.self) private var prefs
    @Environment(TwelveVoltMonitor.self) private var monitor
    @Environment(\.dismiss) private var dismiss
    @State private var fullVIN = false
    @State private var pdf: URL?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Include the full VIN", isOn: $fullVIN)
                } footer: {
                    Text("Masked by default. A dealer usually needs the full VIN to look up the car.")
                }
                Section {
                    if let pdf {
                        ShareLink(item: pdf) { Label("Share the PDF", systemImage: "square.and.arrow.up") }
                    } else {
                        ProgressView()
                    }
                } footer: {
                    Text("Timeline, incidents, voltages, load tests, codes and battery changes. What the app concluded is in its own section at the end.")
                }
            }
            .navigationTitle("Report for the dealer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: fullVIN) { make() }
        }
        .presentationDetents([.medium, .large])
    }

    private func make() {
        let km = obd.latest["odometer"] ?? monitor.history.last { $0.odometerKm != nil }?.odometerKm
        pdf = DealerReportPDF.make(
            monitor: monitor, make: prefs.model.make, car: prefs.model.fullName, vin: prefs.vin.map { fullVIN ? $0 : VIN.masked($0) },
            odometer: km.map { DisplayText.distance(km: $0, miles: prefs.useMiles) }, demo: obd.demo != nil
        )
    }
}
