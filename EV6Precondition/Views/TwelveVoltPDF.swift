import PreconditionKit
import SwiftUI

/// The 12 V report as an A4 PDF, to show a dealer or breakdown service.
@MainActor
enum TwelveVoltPDF {
    static let caveat = "Read over the OBD port with a consumer adapter. Figures marked as from the car are what its own modules reported; the voltage at the OBD port was measured by the adapter and can be a few tenths of a volt out. The verdict is this app's interpretation, using rules of thumb rather than the manufacturer's limits. It isn't a diagnosis. " + TwelveVoltAnalysis.loadTestNote

    static func make(
        analysis: TwelveVoltAnalysis?, sample: TwelveVoltSample?, calibration: PortCalibration, iccu: ICCU.Availability?, samples: [TwelveVoltSample], startTest: StartUpTest?,
        codes: [TroubleCode]?, silentModules: [String], history: [TwelveVoltSnapshot], log: TwelveVoltLog, learning: String?, car: String, vin: String?, odometerKm: Double?, miles: Bool, demo: Bool
    ) -> URL? {
        var first: [AnyView] = [AnyView(CarCard(car: car, vin: vin, odometer: odometerKm.map { DisplayText.distance(km: $0, miles: miles) }))]
        if let analysis {
            first.append(AnyView(Card("The app's interpretation") { TwelveVoltVerdictCard(analysis: analysis) }))
        }
        var details: [AnyView] = []
        if let sample { details.append(AnyView(Card("Readings") { TwelveVoltFigures(sample: sample, iccu: iccu, calibration: calibration, learning: learning) })) }
        if samples.count > 2 { details.append(AnyView(Card("Voltage and current") { TwelveVoltTrend(samples: samples) })) }
        details.append(AnyView(CodesCard(codes: codes, silent: silentModules)))
        if let startTest, startTest.points.count > 2 {
            details.append(AnyView(Card("Start-up test (at the OBD port)") {
                StartUpChart(test: startTest)
                StartUpFigures(test: startTest)
                Text(StartUpTest.samplingNote).font(.caption).foregroundStyle(.secondary)
            }))
        }
        // In cards short enough to move to the next page whole, newest first.
        let shown = Array(history.suffix(21))
        for (n, end) in stride(from: shown.count, to: 0, by: -7).enumerated() {
            let part = Array(shown[max(0, end - 7)..<end])
            if n == 0 { details.append(AnyView(Card("History") { TwelveVoltHistory(history: part, rows: 7, showsChart: false, log: log) })) }
            else { details.append(AnyView(Card("History (continued)") { TwelveVoltHistory(history: part, rows: 7, showsChart: false, log: log) })) }
        }
        if history.filter({ $0.power.isOff && $0.volts != nil }).count >= 2 {
            details.append(AnyView(Card("Voltage with the car off") { TwelveVoltHistory(history: history, rows: 0) }))
        }
        return ReportPDF.write(title: "12 V battery report", fileName: "12 V report", car: car, date: sample?.at ?? Date(), caveat: caveat, sections: [first, details], demo: demo)
    }
}

struct CarCard: View {
    let car: String
    let vin: String?
    let odometer: String?

    var body: some View {
        Card("Car") {
            VStack(alignment: .leading, spacing: 4) {
                Text(car)
                Text("VIN: \(vin ?? "not read")").font(.body.monospaced())
                Text("Mileage: \(odometer ?? "not read")")
            }
            .font(.subheadline)
        }
    }
}

private struct CodesCard: View {
    let codes: [TroubleCode]?
    let silent: [String]

    var body: some View {
        Card("Trouble codes (12 V and charging modules)") {
            VStack(alignment: .leading, spacing: 6) {
                if let codes {
                    Text("Asked: " + Diagnostics.twelveVoltModules.map(\.name).joined(separator: ", ")).foregroundStyle(.secondary)
                    if codes.isEmpty { Text(silent.isEmpty ? "None reported." : "No codes from the modules that answered.") }
                    if !silent.isEmpty { Text("Not checked (no answer): " + silent.joined(separator: ", ")) }
                    ForEach(codes) { code in
                        Text("\(code.displayCode) · \(code.meaning ?? "meaning unknown") · \(code.activityText) · \(ECU.named(code.ecuHeader).name)")
                    }
                } else {
                    Text("Not read.")
                }
            }
            .font(.subheadline)
        }
    }
}

/// Makes the PDF, with the VIN masked unless asked otherwise.
struct TwelveVoltReportSheet: View {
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
                    Text("Masked by default. A dealer may need the full VIN.")
                }
                Section {
                    if let pdf {
                        ShareLink(item: pdf) { Label("Share the PDF", systemImage: "square.and.arrow.up") }
                    } else {
                        ProgressView()
                    }
                } footer: {
                    Text(monitor.codes == nil
                        ? "Trouble codes haven't been read, and the report will say so. Read them on the 12 V screen first to include them."
                        : "Includes the verdict, readings, codes and history.")
                }
            }
            .navigationTitle("12 V report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: fullVIN) { make() }
        }
        .presentationDetents([.medium, .large])
    }

    private func make() {
        let vin = prefs.vin.map { fullVIN ? $0 : VIN.masked($0) }
        pdf = TwelveVoltPDF.make(
            analysis: monitor.latest == nil ? nil : monitor.analysis, sample: monitor.latest, calibration: monitor.calibration, iccu: obd.iccu, samples: monitor.samples,
            startTest: monitor.startTest, codes: monitor.codes, silentModules: monitor.silentModules, history: monitor.history, log: monitor.log, learning: monitor.learning.words, car: prefs.model.fullName, vin: vin,
            odometerKm: obd.latest["odometer"] ?? monitor.history.last { $0.odometerKm != nil }?.odometerKm,
            miles: prefs.useMiles, demo: obd.demo != nil
        )
    }
}
