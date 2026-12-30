import Charts
import PreconditionKit
import SwiftUI

extension TwelveVoltAnalysis.Verdict {
    var color: Color {
        switch self {
        case .chargingNormally, .toppedUp, .restingNormal: return .green
        case .low, .suspect, .lowNotRested: return .orange
        case .recentlyCharging: return .yellow
        case .notCharging, .flat: return .red
        case .awake, .notRested, .cantTell: return .gray
        }
    }

    var symbol: String {
        switch self {
        case .chargingNormally: return "bolt.circle.fill"
        case .toppedUp: return "pause.circle.fill"
        case .restingNormal: return "checkmark.circle.fill"
        case .low, .suspect: return "exclamationmark.triangle.fill"
        case .lowNotRested: return "clock.badge.exclamationmark.fill"
        case .recentlyCharging: return "clock.fill"
        case .notCharging, .flat: return "exclamationmark.octagon.fill"
        case .awake: return "powersleep"
        case .notRested, .cantTell: return "questionmark.circle.fill"
        }
    }

    /// For the history list.
    var short: String {
        switch self {
        case .chargingNormally: return "Charging"
        case .toppedUp: return "Topped up"
        case .restingNormal: return "Normal"
        case .low: return "Low charge"
        case .lowNotRested: return "Low, not rested"
        case .recentlyCharging: return "Recently charging"
        case .suspect: return "Suspect"
        case .notCharging: return "Not charging"
        case .flat: return "Very low charge"
        case .awake: return "Awake, not judged"
        case .notRested: return "Not rested, not judged"
        case .cantTell: return "Not judged"
        }
    }
}

private func volts(_ v: Double?) -> String { v.map { String(format: "%.1f V", $0) } ?? "–" }
private func amps(_ v: Double?, signed: Bool = false) -> String { v.map { String(format: signed ? "%+.1f A" : "%.1f A", $0) } ?? "–" }

// MARK: - Card

/// The 12 V battery at a glance, on the Car tab.
struct TwelveVoltCard: View {
    @Environment(OBDService.self) private var obd
    @Environment(TwelveVoltMonitor.self) private var monitor

    var body: some View {
        NavigationLink {
            TwelveVoltView()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "minus.plus.batteryblock.fill")
                    .font(.title2)
                    .foregroundStyle(monitor.analysis?.verdict.color ?? .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.headline).monospacedDigit()
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .liveSensors(TwelveVoltSample.sensorIDs.filter { obd.sensor($0) != nil }, screen: "twelve-volt-card")
        .onAppear { monitor.want("card", every: 5) }
        .onDisappear { monitor.release("card") }
    }

    private var headline: String {
        guard let sample = monitor.latest, let v = sample.volts else { return "12 V battery" }
        if sample.voltsFromPort { return String(format: "%.1f V at the OBD port", v) }
        var parts = [String(format: "12 V: %.1f V", v)]
        if let soc = sample.iccu?.batterySocPercent { parts.append(String(format: "%.0f%%", soc)) }
        if let a = sample.iccu?.batteryAmps { parts.append(a > 0.5 ? "charging" : a < -0.5 ? "draining" : "steady") }
        return parts.joined(separator: " · ")
    }

    private var detail: String {
        if monitor.latest != nil, let analysis = monitor.analysis { return analysis.title }
        if let last = monitor.history.last, obd.demo == nil {
            return "Last read \(volts(last.volts))\(last.batteryVolts == nil ? " at the OBD port" : ""), \(DisplayText.age(of: last.date, now: Date()))"
        }
        return obd.adapterConnected ? "Reading…" : "Connect the adapter to check it, even if the car won't start"
    }
}

// MARK: - Screen

/// Is the car charging its 12 V battery, how does the battery look, and what can be shown to a dealer.
struct TwelveVoltView: View {
    @Environment(OBDService.self) private var obd
    @Environment(TwelveVoltMonitor.self) private var monitor
    @State private var sharing = false
    @State private var sharingDealer = false
    @State private var showingAdapters = false
    @State private var confirmDelete = false
    @State private var allHistory = false
    /// Two tabs can each have this screen open: each asks for itself.
    @State private var id = UUID().uuidString

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !obd.adapterConnected {
                    NotConnectedHint()
                }
                if obd.demo != nil {
                    HStack {
                        Text("Demo car").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        DemoScenarioPicker().labelsHidden()
                    }
                }
                if let analysis = monitor.analysis {
                    TwelveVoltVerdictCard(analysis: analysis)
                    if monitor.latest?.power.isOff == true { restQuestion }
                }
                if let check = monitor.chargingCheck { ChargingCheckCard(check: check) }
                IncidentsCard()
                if obd.adapterConnected {
                    Card("Now") { TwelveVoltFigures(sample: monitor.latest, iccu: obd.iccu, portUnsupported: monitor.portUnsupported, calibration: monitor.calibration, learning: monitor.learning.words) }
                }
                if let reading = monitor.latest?.iccu {
                    Card("Where the power goes") { TwelveVoltFlow(reading: reading) }
                }
                if monitor.samples.count > 2 {
                    Card("Voltage and current") { TwelveVoltTrend(samples: monitor.samples) }
                }
                Card("Start-up test") { StartUpTestSection() }
                BatteryRecordsCard()
                if !monitor.history.isEmpty {
                    Card("History") {
                        TwelveVoltHistory(history: monitor.history, rows: allHistory ? 200 : 8, log: monitor.log)
                        if monitor.history.count > 8 {
                            Button(allHistory ? "Show fewer" : "Show all \(monitor.history.count)") { allHistory.toggle() }.font(.footnote)
                        }
                        if obd.demo == nil {
                            Button("Delete this car's history", role: .destructive) { confirmDelete = true }
                                .font(.footnote)
                        }
                    }
                }
                Card("Related trouble codes") { codes }
                Text("\(TwelveVoltAnalysis.loadTestNote)\n\nUnplug the adapter when you park: some draw power from the 12 V battery or stop the car going to sleep.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            .padding(16)
        }
        .background(Color.black)
        .navigationTitle("12 V battery")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ConnectionButton(showingAdapters: $showingAdapters)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("12 V report") { sharing = true }
                        .disabled(monitor.analysis == nil && monitor.history.isEmpty)
                    Button("Full report for the dealer") { sharingDealer = true }
                } label: {
                    Label("Share report", systemImage: "square.and.arrow.up")
                }
            }
        }
        .liveSensors((TwelveVoltSample.sensorIDs + ["odometer"]).filter { obd.sensor($0) != nil }, screen: "twelve-volt-\(id)")
        .onAppear {
            monitor.want(id, every: 1)
            ScreenAwake.hold(id)
        }
        .onDisappear {
            monitor.release(id)
            ScreenAwake.release(id)
            // It holds off all other live data, so it can't be left running unseen.
            if monitor.startTestRunning { monitor.closeStartTest() }
        }
        .sheet(isPresented: $sharing) { TwelveVoltReportSheet() }
        .sheet(isPresented: $sharingDealer) { DealerReportSheet() }
        .sheet(isPresented: $showingAdapters) { AdapterPicker(link: obd.link) }
        .confirmationDialog("Delete this car's 12 V history?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { TwelveVoltStore.shared.delete(Set(monitor.history.map(\.id))) }
        }
    }

    private static let asked = Diagnostics.twelveVoltModules.map(\.name).joined(separator: ", ")

    private var restQuestion: some View {
        @Bindable var monitor = monitor
        let asleep = monitor.latest?.power == .asleep
        return Card("Has it been parked for over 3 hours?") {
            if asleep {
                Picker("Last used", selection: $monitor.restChoice) {
                    ForEach(TwelveVoltMonitor.Rest.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Over 3 hours means parked, locked and not charging for all of that time. Only you can know: a car that doesn't answer isn't proof. The app then uses its first reading after connecting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("The car is awake, so the battery can't be judged now however long it was parked. Even a new battery reads low like this.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let seen = monitor.seenCharging {
                Label("Recently charging: the app saw it at \(seen.formatted(date: .omitted, time: .shortened)).", systemImage: "bolt.fill")
                    .font(.subheadline)
                    .foregroundStyle(.yellow)
            } else {
                Toggle("Recently charging", isOn: $monitor.markedCharging)
                Text("Turn this on if it was plugged in and charging in the last 3 hours, such as overnight. The app can't see that by itself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var codes: some View {
        if let list = monitor.codes {
            let related = list.filter(\.concernsTwelveVolt)
            let gone = monitor.codeHistory.filter { !$0.isPresent && $0.code.concernsTwelveVolt }
            if related.isEmpty {
                Text(monitor.silentModules.isEmpty ? "None. Every module asked gave its codes: \(Self.asked)." : "No codes from the modules that answered, but not every module did.")
                    .font(.subheadline)
            }
            if !monitor.silentModules.isEmpty {
                Label("Not checked: " + monitor.silentModules.joined(separator: ", "), systemImage: "questionmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            ForEach(gone) { CodeHistoryRow(item: $0) }
            ForEach(related) { code in
                VStack(alignment: .leading, spacing: 2) {
                    Text(code.displayCode).font(.body.monospaced().weight(.semibold))
                    Text(code.meaning ?? TroubleCode.unknownMeaning).font(.subheadline)
                    Text(code.activityText).font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            Text("Reads only: \(Self.asked). Nothing is changed or cleared.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        if let error = monitor.codesError {
            Text(error).font(.footnote).foregroundStyle(.orange)
        }
        Button {
            Task { await monitor.readCodes() }
        } label: {
            HStack {
                Text(monitor.codes == nil ? "Read codes" : "Read again")
                if monitor.readingCodes { ProgressView().controlSize(.small) }
            }
        }
        .buttonStyle(.bordered)
        .disabled(obd.carState != .connected || monitor.readingCodes)
        NavigationLink { CodeHistoryView() } label: { Label("Code history", systemImage: "clock.arrow.circlepath").font(.subheadline) }
        Label(CodeHistory.saveFirst, systemImage: "exclamationmark.bubble")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

// MARK: - Pieces, shared with the PDF

struct TwelveVoltVerdictCard: View {
    let analysis: TwelveVoltAnalysis

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: analysis.verdict.symbol).font(.title).foregroundStyle(analysis.verdict.color)
                Text(analysis.title).font(.title3.weight(.bold))
            }
            .accessibilityElement(children: .combine)
            Text(analysis.summary).font(.subheadline)
            lines("Why", analysis.reasons)
            lines("What to do", analysis.nextSteps)
            lines("Not checked", analysis.notChecked)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(analysis.verdict.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private func lines(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(items, id: \.self) { Text("• " + $0).font(.subheadline) }
            }
        }
    }
}

struct TwelveVoltFigures: View {
    let sample: TwelveVoltSample?
    var iccu: ICCU.Availability?
    var portUnsupported = false
    var calibration: PortCalibration?
    /// What to say when the car gives no charge %.
    var learning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Car", sample?.power.words ?? "–")
            header("From the car")
            if iccu == .unsupported {
                note("ICCU 12 V data: not available on this car.")
            } else if let r = sample?.iccu {
                row("12 V battery", volts(r.batteryVolts))
                row("Battery current (+ charging)", amps(r.batteryAmps, signed: true))
                row("Battery charge", r.batterySocPercent.map { String(format: "%.0f%%", $0) } ?? "Not given by the car")
                if r.batterySocPercent == nil, let learning { note(learning) }
                row("Battery temperature", r.batteryTempC.map { String(format: "%.0f °C", $0) } ?? "–")
                row("ICCU output", "\(volts(r.ldcVolts)), \(amps(r.ldcAmps))")
                row("ICCU input (main battery)", r.ldcInputVolts.map { String(format: "%.0f V", $0) } ?? "–")
                row("ICCU temperature", r.ldcTempC.map { String(format: "%.0f °C", $0) } ?? "–")
                row("Car's 12 V load", amps(r.carLoadAmps))
            } else {
                note("The ICCU isn't answering. That's normal with the car off: it sleeps.")
            }
            row("12 V battery (from the BMS)", volts(sample?.bmsVolts))
            header("From the adapter")
            if portUnsupported {
                note("This adapter can't measure the voltage at the OBD port.")
            } else {
                row("At the OBD port", volts(sample?.portVolts))
                if let calibration, sample?.portVolts != nil { note(calibration.words + ".") }
            }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// Main battery, ICCU, then the 12 V battery and the car.
struct TwelveVoltFlow: View {
    let reading: ICCU.Reading

    private var running: Bool { (reading.ldcAmps ?? 0) >= TwelveVoltLimits.idleAmps }
    private var battery: Double { reading.batteryAmps ?? 0 }

    var body: some View {
        HStack(spacing: 8) {
            node("Main battery", "bolt.batteryblock.fill", volts(reading.ldcInputVolts))
            arrow("arrow.right", on: running)
            node("ICCU", "arrow.triangle.2.circlepath", amps(reading.ldcAmps))
            VStack(spacing: 26) {
                arrow(battery < -0.5 ? "arrow.left" : "arrow.right", on: abs(battery) > 0.5, color: battery < -0.5 ? .orange : .green)
                arrow("arrow.right", on: (reading.carLoadAmps ?? 0) > 0.5)
            }
            VStack(spacing: 14) {
                node("12 V battery", "minus.plus.batteryblock.fill", amps(reading.batteryAmps, signed: true))
                node("Car", "car.fill", amps(reading.carLoadAmps))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("ICCU putting out \(amps(reading.ldcAmps)), 12 V battery \(battery < -0.5 ? "draining" : "charging") at \(amps(abs(battery))), car using \(amps(reading.carLoadAmps))")
    }

    private func node(_ title: String, _ icon: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Text(value).font(.caption.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity)
    }

    private func arrow(_ name: String, on: Bool, color: Color = .green) -> some View {
        Image(systemName: name).foregroundStyle(on ? color : Color.gray.opacity(0.4))
    }
}

struct TwelveVoltTrend: View {
    let samples: [TwelveVoltSample]

    private struct Point: Identifiable {
        let id: String
        let at: Date
        let value: Double
        let source: String
        /// The unbroken stretch it belongs to: each is its own line, so none crosses a gap.
        let stretch: String
    }

    /// At most about 300 points a source, keeping the ends of every stretch.
    private func points(_ source: String, _ value: (TwelveVoltSample) -> Double?) -> [Point] {
        let step = max(1, samples.count / 300)
        return TwelveVoltSample.segments(samples, value).enumerated().flatMap { n, stretch in
            stretch.enumerated().compactMap { i, p in
                guard i % step == 0 || i == stretch.count - 1 else { return nil }
                return Point(id: "\(source)-\(n)-\(i)", at: p.at, value: p.value, source: source, stretch: "\(source)-\(n)")
            }
        }
    }

    var body: some View {
        let battery = points("Battery") { $0.iccu?.batteryVolts ?? $0.bmsVolts }
        let port = points("OBD port") { $0.portVolts }
        let current = points("Current") { $0.iccu?.batteryAmps }
        VStack(alignment: .leading, spacing: 12) {
            Chart {
                ForEach(battery) { line($0) }
                ForEach(port) { line($0) }
            }
            .chartForegroundStyleScale(["Battery": Color.green, "OBD port": Color.cyan])
            .chartYScale(domain: AxisRange.around((battery + port).map(\.value)))
            .chartYAxisLabel("V")
            .frame(height: 150)
            if current.count > 2 {
                Chart {
                    RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.primary.opacity(0.3))
                    ForEach(current) { p in
                        LineMark(x: .value("Time", p.at), y: .value("A", p.value), series: .value("Stretch", p.stretch)).foregroundStyle(.orange)
                    }
                }
                .chartYAxisLabel("A into the battery")
                .frame(height: 110)
            }
            Text("A break in a line means nothing was read then.").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func line(_ p: Point) -> some ChartContent {
        LineMark(x: .value("Time", p.at), y: .value("Volts", p.value), series: .value("Stretch", p.stretch))
            .foregroundStyle(by: .value("Source", p.source))
    }
}

struct TwelveVoltHistory: View {
    let history: [TwelveVoltSnapshot]
    var rows = 8
    var showsChart = true
    /// To label each entry with its battery.
    var log = TwelveVoltLog()

    private var off: [TwelveVoltSnapshot] { history.filter { $0.power.isOff && $0.volts != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsChart, off.count >= 2 {
                Chart(off) { s in
                    LineMark(x: .value("Date", s.date), y: .value("Volts", s.volts ?? 0))
                        .foregroundStyle(Color.gray.opacity(0.5))
                    PointMark(x: .value("Date", s.date), y: .value("Volts", s.volts ?? 0))
                        // Only a rested reading says anything about the battery.
                        .foregroundStyle(s.restedVolts == nil ? Color.gray : s.isLowAtRest ? Color.orange : Color.green)
                }
                .chartYScale(domain: AxisRange.around(off.compactMap(\.volts)))
                .chartYAxisLabel("V with the car off")
                .frame(height: 120)
            }
            ForEach(history.suffix(rows).reversed()) { s in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(when(s)).font(.subheadline)
                        Text(detail(s)).font(.caption).foregroundStyle(.secondary)
                    }
                    // Wraps onto as many lines as it needs, in the PDF too, where there's no scrolling to find room.
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(volts(s.volts)).font(.subheadline.weight(.semibold)).monospacedDigit()
                        Text(s.shownVerdict.short).font(.caption).foregroundStyle(s.shownVerdict.color).multilineTextAlignment(.trailing)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 110, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// The stretch it was in this state, ending at the time of the readings shown.
    private func when(_ s: TwelveVoltSnapshot) -> String {
        guard let since = s.since, s.date.timeIntervalSince(since) >= 60 else { return s.date.formatted(date: .abbreviated, time: .shortened) }
        let sameDay = Calendar.current.isDate(since, inSameDayAs: s.date)
        return since.formatted(date: .abbreviated, time: .shortened) + " – " + s.date.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
    }

    private func detail(_ s: TwelveVoltSnapshot) -> String {
        var parts = [s.power.words]
        if s.batteryVolts == nil, s.portVolts != nil { parts.append(s.portCalibrated == true ? "at the OBD port, corrected" : "at the OBD port, not checked") }
        if s.power.isOff { parts.append(s.restedVolts != nil ? "rested" : s.recentlyCharged == true ? "recently charging" : s.rested == false ? "not rested" : "not known to be rested") }
        if let a = s.batteryAmps { parts.append(amps(a, signed: true)) }
        if let soc = s.socPercent { parts.append(String(format: "%.0f%%", soc)) }
        if let low = s.startLowestVolts { parts.append(String(format: "start-up low %.1f V", low)) }
        if let battery = log.batteryLabel(at: s.date) { parts.append(battery) }
        if s.vinUnread == true { parts.append("VIN not read at the time") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Start-up test

private struct StartUpTestSection: View {
    @Environment(OBDService.self) private var obd
    @Environment(TwelveVoltMonitor.self) private var monitor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let test = monitor.startTest {
                Text(instruction(test)).font(.subheadline.weight(.semibold))
                if test.points.count > 2 { StartUpChart(test: test) }
                if let resting = test.restingVolts {
                    if !test.calibrated {
                        Label(String(format: "%.1f V, uncalibrated: this adapter hasn't been checked against the car yet, so it could be a volt out.", resting), systemImage: "questionmark.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if test.isWeak {
                        Label(String(format: "%.1f V is low enough that the car may not start, whatever the reason. Try once only.", resting), systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                StartUpFigures(test: test)
                if let comparison = monitor.startComparison {
                    Text(comparison.words).font(.footnote).foregroundStyle(.secondary)
                }
                if monitor.startTestRunning {
                    if test.phase == .waiting, obd.demo != nil {
                        Button("Press Start (demo car)") { monitor.pressDemoStart() }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .foregroundStyle(Color.black)
                    }
                    Button("Stop the test", role: .cancel) { monitor.closeStartTest() }.buttonStyle(.bordered)
                } else {
                    Button("Done") { monitor.closeStartTest() }.buttonStyle(.bordered)
                }
            } else {
                Text("Watches the 12 V battery as the car starts. Connect with the car off, begin the test, then press the brake and Start when asked. Stay in Park.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Begin") { monitor.beginStartTest() }
                    .buttonStyle(.bordered)
                    .disabled(!monitor.canTestStart)
                if !monitor.canTestStart {
                    Text(monitor.portUnsupported ? "This adapter can't measure the voltage." : "Needs the adapter connected and the car off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(StartUpTest.samplingNote + " One start is enough.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func instruction(_ test: StartUpTest) -> String {
        switch test.phase {
        case .resting: return "Measuring the resting voltage. Leave the car alone."
        case .waiting: return "Now press the brake and Start. It's still recording."
        case .starting: return "Starting… waiting for READY."
        case .settling: return "READY. Watching the voltage for a minute."
        case .noStart: return "No start seen. Begin again when you're ready."
        case .finished: return test.settledVolts == nil ? "READY didn't show within two minutes." : "Finished."
        }
    }
}

struct StartUpChart: View {
    let test: StartUpTest

    var body: some View {
        Chart(Array(test.points.enumerated()), id: \.offset) { item in
            LineMark(x: .value("Seconds", item.element.seconds), y: .value("Volts", item.element.volts))
                .foregroundStyle(.cyan)
        }
        .chartXAxisLabel("seconds")
        .chartYAxisLabel("V at the OBD port")
        .chartYScale(domain: AxisRange.around(test.points.map(\.volts)))
        .frame(height: 140)
    }
}

struct StartUpFigures: View {
    let test: StartUpTest

    var body: some View {
        VStack(spacing: 6) {
            row(test.calibrated ? "Resting" : "Resting (uncalibrated)", volts(test.restingVolts))
            row("Lowest while starting", volts(test.lowestVolts))
            row(test.readyFromVoltage ? "Time to charging" : "Time to READY", test.secondsToReady.map { String(format: "%.1f s", $0) } ?? "–")
            row("After a minute", volts(test.settledVolts))
            row("Readings a second", String(format: "%.1f", test.samplesPerSecond))
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.subheadline)
    }
}
