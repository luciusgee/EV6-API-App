import PreconditionKit
import SwiftUI

/// For standing next to a car that won't start: one thing to do at a time, in big type. It records the
/// voltage and codes by itself.
struct WontStartView: View {
    @Environment(OBDService.self) private var obd
    @Environment(TwelveVoltMonitor.self) private var monitor
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step = .stop
    @State private var showingAdapters = false
    @State private var confirmDiscard = false
    @State private var id = UUID().uuidString

    private enum Step: Int { case stop, lock, wait, tryOnce, help, started, saved }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    voltage
                    current
                    recorded
                }
                .padding(20)
            }
            .background(Color.black)
            .navigationTitle("It won't start")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { if step == .saved { finish() } else { confirmDiscard = true } }
                }
            }
            .confirmationDialog("Keep this incident?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Keep it") { finish() }
                Button("Throw it away", role: .destructive) {
                    monitor.discardIncident()
                    dismiss()
                }
            }
            .sheet(isPresented: $showingAdapters) { AdapterPicker(link: obd.link) }
        }
        .preferredColorScheme(.dark)
        .liveSensors(TwelveVoltSample.sensorIDs.filter { obd.sensor($0) != nil }, screen: "wont-start-\(id)")
        .onAppear {
            monitor.want(id, every: 1)
            ScreenAwake.hold(id)
            monitor.beginIncident()
        }
        .onDisappear {
            monitor.release(id)
            ScreenAwake.release(id)
            monitor.endIncident()
        }
    }

    private func finish() {
        monitor.endIncident()
        dismiss()
    }

    // MARK: Voltage

    @ViewBuilder
    private var voltage: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let sample = monitor.latest, let v = sample.volts {
                Text(String(format: "%.1f V", v)).font(.system(size: 56, weight: .heavy)).monospacedDigit()
                Text(sample.voltsFromPort ? (sample.portCalibrated ? "At the OBD port, corrected" : "At the OBD port, not checked against the car") : "12 V battery, from the car")
                    .foregroundStyle(.secondary)
            } else if obd.adapterConnected {
                Text("Reading the voltage…").font(.title3)
            } else {
                Text("Adapter not connected").font(.title3.weight(.semibold))
                Text("You can follow the steps without it. With it plugged in, the voltage and codes are recorded for you.").foregroundStyle(.secondary)
                Button("Connect") { if !obd.connect() { showingAdapters = true } }
                    .buttonStyle(.bordered)
            }
        }
    }

    // MARK: Steps

    @ViewBuilder
    private var current: some View {
        switch step {
        case .stop:
            card("1", "Stop pressing Start", "Every try takes more out of the 12 V battery.") {
                big("I've stopped") { step = .lock }
            }
        case .lock:
            card("2", "Switch off, get out and lock the car", "Close every door and the boot, and take the key away from the car. This lets its computers go to sleep.") {
                big("It's locked: start the wait") {
                    monitor.editIncident { $0.waitBegan = Date() }
                    monitor.leaveAlone(true)
                    step = .wait
                }
            }
        case .wait:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let waited = max(0, context.date.timeIntervalSince(monitor.incident?.waitBegan ?? context.date))
                let ready = waited >= StartIncident.waitLeast
                card("3", ready ? "You can try now" : "Wait 5 to 10 minutes", ready
                    ? "Up to 10 minutes gives it a better chance."
                    : "Leave the car locked. The app isn't asking it anything, so it can sleep.") {
                    Text(clock(waited)).font(.system(size: 48, weight: .bold)).monospacedDigit().frame(maxWidth: .infinity)
                    ProgressView(value: min(waited, StartIncident.waitMost), total: StartIncident.waitMost).tint(ready ? .green : .orange)
                    big(ready ? "Try once" : "Skip the wait", tint: ready ? .green : .gray) {
                        monitor.leaveAlone(false)
                        step = .tryOnce
                    }
                }
            }
        case .tryOnce:
            card("4", "Try once", "Get in, press the brake firmly and press Start once. If it doesn't show READY, don't try again.") {
                if obd.demo != nil { Button("Press Start (demo car)") { monitor.pressDemoStart() }.buttonStyle(.bordered) }
                big("It started") {
                    monitor.editIncident { $0.outcome = .startedAfterWait }
                    step = .started
                }
                big("It didn't start", tint: .orange) { step = .help }
            }
        case .help:
            card("5", "Use a jump pack, or call breakdown", "Connect a jump pack to the 12 V battery the way the owner's manual shows. If you haven't got one or aren't sure, call your breakdown service.") {
                big("The jump pack started it") {
                    monitor.editIncident { $0.outcome = .jumpStarted }
                    step = .started
                }
                big("I'm calling breakdown", tint: .orange) {
                    monitor.editIncident { $0.outcome = .breakdown }
                    step = .saved
                }
            }
        case .started:
            card("6", "Check it's charging", "Starting doesn't mean it's fixed. Leave it READY and look below: if it says it isn't charging, don't set off.") {
                if let analysis = monitor.analysis, monitor.latest != nil {
                    Label(analysis.title, systemImage: analysis.verdict.symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(analysis.verdict.color)
                    Text(analysis.summary).foregroundStyle(.secondary)
                } else {
                    Text("Not known: the adapter isn't giving readings.").foregroundStyle(.secondary)
                }
                big("Save") { step = .saved }
            }
        case .saved:
            card("✓", "Saved", "It's in the 12 V history with the time, voltages and codes, and in the report for a dealer. It can happen again until the cause is found.") {
                big("Done") { finish() }
            }
        }
    }

    private func card(_ number: String, _ title: String, _ text: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                Text(number)
                    .font(.title2.weight(.heavy))
                    .foregroundStyle(Color.black)
                    .frame(width: 44, height: 44)
                    .background(Color.orange, in: Circle())
                Text(title).font(.largeTitle.weight(.bold)).fixedSize(horizontal: false, vertical: true)
            }
            Text(text).font(.title3).fixedSize(horizontal: false, vertical: true)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func big(_ title: String, tint: Color = .green, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.title3.weight(.bold)).frame(maxWidth: .infinity).padding(.vertical, 12)
        }
        .buttonStyle(.borderedProminent)
        .tint(tint)
        .foregroundStyle(Color.on(tint))
    }

    private func clock(_ seconds: Double) -> String { String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }

    // MARK: What's been kept

    @ViewBuilder
    private var recorded: some View {
        if let i = monitor.incident {
            VStack(alignment: .leading, spacing: 6) {
                Text("Recorded").font(.headline)
                Text("Started: " + i.date.formatted(date: .abbreviated, time: .shortened))
                Text("Voltage: " + (i.readings.first?.words ?? "not read yet"))
                Text("Codes: " + codes(i))
                Text("Last charge seen: " + (i.lastCharge?.formatted(date: .abbreviated, time: .shortened) ?? "not known"))
                Text("Last drive seen: " + (i.lastDrive?.formatted(date: .abbreviated, time: .shortened) ?? "not known"))
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    private func codes(_ i: StartIncident) -> String {
        guard let codes = i.codes else { return "read as soon as the car answers" }
        let missed = i.silentModules.isEmpty ? "" : " (not every module answered)"
        return (codes.isEmpty ? "none" : codes.map(\.displayCode).joined(separator: ", ")) + missed
    }
}
