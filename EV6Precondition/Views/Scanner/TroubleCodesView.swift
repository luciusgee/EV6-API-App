import PreconditionKit
import SwiftUI

/// What to say before and after asking every module.
enum ScanSafety {
    static let before = "Park, stay in Park, and don't drive until the scan has finished."
    static let speedUnknown = "The app can't read the car's speed. Only carry on if it's parked."
    static let warnings = "If ABS, ESC, parking brake or steering warnings come on: stop scanning, unplug the adapter and restart the car. Don't drive if any of them stay on."
    static let moving = "The car is moving. Park before scanning."
}

/// Reads trouble codes from every module, explains them, and clears them.
struct TroubleCodesView: View {
    @Environment(OBDService.self) private var obd
    @Environment(Preferences.self) private var prefs
    @Environment(TwelveVoltMonitor.self) private var monitor
    @State private var modules: [Diagnostics.ModuleCodes] = []
    @State private var emission: [TroubleCode] = []
    /// The connection these codes came from: they're never shown, shared or cleared against another car.
    @State private var session: ELM327?
    @State private var car = ""
    @State private var vin: String?
    /// The emission codes couldn't be read in a full scan.
    @State private var emissionMissed = false
    @State private var progress: (Int, Int)?
    @State private var busy = false
    @State private var lastScan: Scan?
    @State private var readAt: Date?
    @State private var error: String?
    @State private var confirmScan = false
    @State private var speedUnknown = false
    @State private var confirmClear: ECU?
    @State private var confirmClearAll = false
    @State private var sharing = false
    @State private var detail: TroubleCode?

    private enum Scan { case full, twelveVolt, generic }

    private var stored: [TroubleCode] { emission.filter { $0.source == .emission } }
    private var permanent: [TroubleCode] { emission.filter { $0.source == .permanent } }
    private var all: [TroubleCode] { modules.flatMap(\.codes) + emission }
    private var clearable: Bool { all.contains(where: \.isClearable) }
    /// Any other car: only the standard emission codes, no modules to walk.
    private var generic: Bool { prefs.platform == .generic }

    var body: some View {
        List {
            NotConnectedHint()
            if all.contains(where: \.isICCURecallCode) { recallBanner }
            scanSection
            historySection
            if !stored.isEmpty {
                Section("Emission codes (OBD-II)") {
                    ForEach(stored) { code in CodeRow(code: code) { detail = code } }
                }
            }
            if !permanent.isEmpty {
                Section {
                    ForEach(permanent) { code in CodeRow(code: code) { detail = code } }
                } header: {
                    Text("Permanent codes (OBD-II)")
                } footer: {
                    Text("The car clears these itself once it has checked the fault is gone. No scanner can.")
                }
            }
            ForEach(modules, id: \.ecu) { module in
                Section {
                    if module.unreadable {
                        Label("Answered, but wouldn't give its codes", systemImage: "questionmark.circle.fill")
                            .foregroundStyle(.orange)
                    } else if module.codes.isEmpty {
                        Label("No codes", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    ForEach(module.codes) { code in CodeRow(code: code) { detail = code } }
                } header: {
                    HStack {
                        Text(module.ecu.name)
                        Spacer()
                        if !module.codes.isEmpty {
                            Button("Clear") { confirmClear = module.ecu }
                                .font(.caption.weight(.semibold))
                                .textCase(nil)
                        }
                    }
                }
            }
        }
        .navigationTitle("Trouble codes")
        .toolbar {
            if lastScan != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { sharing = true } label: { Label("Save or share", systemImage: "square.and.arrow.up") }
                }
            }
            if clearable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear All", role: .destructive) { confirmClearAll = true }
                }
            }
        }
        .confirmationDialog("Is the car parked?", isPresented: $confirmScan, titleVisibility: .visible) {
            Button("It's parked: scan every module") { Task { await fullScan() } }
        } message: {
            Text((speedUnknown ? ScanSafety.speedUnknown + " " : "") + ScanSafety.before + "\n\n" + ScanSafety.warnings)
        }
        .confirmationDialog(
            "Clear codes in \(confirmClear?.name ?? "")?",
            isPresented: Binding(get: { confirmClear != nil }, set: { if !$0 { confirmClear = nil } }),
            titleVisibility: .visible
        ) {
            Button("Save the list first") { sharing = true }
            Button("Clear Codes", role: .destructive) {
                if let ecu = confirmClear { Task { await clear([ecu]) } }
            }
        } message: {
            Text("Clearing doesn't fix anything: a real fault comes straight back, and a dealer can't see what was cleared. The car must be switched on, and not driving."
                + (confirmClear.map { Self.safety.contains($0.header) } == true
                    ? " This is a safety system: have a real fault here checked before driving." : ""))
        }
        .confirmationDialog("Clear all trouble codes?", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("Save the list first") { sharing = true }
            Button("Clear All Codes", role: .destructive) {
                Task { await clear(modules.filter { !$0.codes.isEmpty }.map(\.ecu), emission: !stored.isEmpty) }
            }
        } message: {
            Text("Clearing doesn't fix anything: a real fault comes straight back, and a dealer can't see what was cleared. Permanent codes stay. The car must be switched on, and not driving.")
        }
        .sheet(isPresented: $sharing) {
            CodeListSheet(text: TroubleCode.report(all, asked: asked, missed: missed, car: car, vin: vin, at: readAt ?? Date()))
        }
        .onChange(of: obd.elm.map { ObjectIdentifier($0) }) { if session !== obd.elm { reset() } }
        .sheet(item: $detail) { code in
            CodeDetail(code: code)
        }
    }

    private func reset() {
        modules = []
        emission = []
        emissionMissed = false
        lastScan = nil
        readAt = nil
        error = nil
        sharing = false
        detail = nil
        confirmClear = nil
        confirmClearAll = false
    }

    /// Remembers whose codes these are.
    private func finished(_ scan: Scan, _ elm: ELM327) {
        session = elm
        car = (obd.demo != nil ? "DEMO " : "") + prefs.model.fullName
        vin = prefs.vin
        lastScan = scan
        readAt = Date()
        monitor.keep(modules: modules, emission: scan == .twelveVolt || emissionMissed ? nil : emission)
    }

    private var asked: String {
        switch lastScan {
        case .twelveVolt?: return "only " + Diagnostics.twelveVoltModules.map(\.name).joined(separator: ", ")
        case .generic?: return "OBD-II emission codes only"
        default: return "every module the app knows (\(modules.count) answered), and OBD-II emission codes"
        }
    }

    private var missed: [String] {
        var out: [String] = []
        switch lastScan {
        case .twelveVolt?: out = Diagnostics.missing(from: modules, asked: Diagnostics.twelveVoltModules)
        case .full?: out = Diagnostics.missing(from: modules, asked: ECU.egmp)
        default: break
        }
        if emissionMissed { out.append("OBD-II emission codes") }
        return out
    }

    private var recallBanner: some View {
        Section {
            NavigationLink {
                TwelveVoltView()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label("P1A90-96: 12 V charging fault code", systemImage: "exclamationmark.octagon.fill")
                        .font(.headline)
                        .foregroundStyle(.red)
                    Text("DC/DC converter input voltage sensor fault. Kia's ICCU recall bulletin checks for this code: ask a dealer. Tap to see whether the 12 V battery is charging.")
                        .font(.subheadline)
                }
            }
        }
    }

    /// Codes seen before that have gone, so an empty list doesn't look as if nothing ever happened.
    private var historySection: some View {
        let gone = monitor.codeHistory.filter { !$0.isPresent }
        return Section {
            ForEach(gone.prefix(3)) { CodeHistoryRow(item: $0) }
            NavigationLink { CodeHistoryView() } label: { Label("Code history", systemImage: "clock.arrow.circlepath") }
        } header: {
            if !gone.isEmpty { Text("No longer present") }
        } footer: {
            Text("Every scan is kept with its date. " + CodeHistory.saveFirst)
        }
    }

    private var scanSection: some View {
        Section {
            Button {
                Task { await askToScan() }
            } label: {
                HStack {
                    Label(generic ? "Read Trouble Codes" : "Scan All Modules", systemImage: "magnifyingglass")
                    Spacer()
                    if busy { ProgressView() }
                }
            }
            .disabled(obd.carState != .connected || busy)
            if !generic {
                Button {
                    Task { await quickScan() }
                } label: {
                    Label("12 V and charging only", systemImage: "minus.plus.batteryblock")
                }
                .disabled(obd.carState != .connected || busy)
            }
            if let progress, !generic {
                ProgressView(value: Double(progress.0), total: Double(max(progress.1, 1))) {
                    Text("Checking module \(progress.0) of \(progress.1)").font(.caption)
                }
            }
            if let error {
                Text(error).foregroundStyle(.orange).font(.footnote)
            }
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        guard let lastScan, !busy else {
            return generic
                ? "Reads the engine's stored, pending and permanent emission codes (OBD-II) with the car switched on."
                : "Scan All asks each module for its codes and takes about 30 seconds with the car switched on. The 12 V scan asks only the ICCU, VCMS, battery and vehicle control modules."
        }
        let n = all.count
        let count = n == 0 ? "No trouble codes" : "\(n) code\(n == 1 ? "" : "s")"
        switch lastScan {
        case .generic: return n == 0 ? "No emission trouble codes." : count + "."
        case .twelveVolt:
            return count + " in the 12 V and charging modules" + (missed.isEmpty ? "" : " that answered. Not checked: \(missed.joined(separator: ", "))")
                + ". The other modules weren't asked."
        case .full:
            return count + " in the \(modules.count) modules that answered. "
                + (missed.isEmpty ? "" : "Not checked, as they didn't answer or aren't fitted: \(missed.joined(separator: ", ")). ") + ScanSafety.warnings
        }
    }

    /// Refuses while moving; otherwise asks for the car to be parked first.
    private func askToScan() async {
        error = nil
        busy = true
        let kmh = await obd.speedNow()
        busy = false
        if let kmh, kmh > 0 {
            error = ScanSafety.moving
            return
        }
        if generic { return await readGeneric() }
        speedUnknown = kmh == nil
        confirmScan = true
    }

    /// Any other car: the standard emission codes every OBD-II car keeps.
    private func readGeneric() async {
        guard let elm = obd.elm else { return }
        busy = true
        defer { busy = false }
        modules = []
        emission = []
        lastScan = nil
        guard let found = await readEmission(Diagnostics(elm: elm)), obd.elm === elm else { return }
        emission = found
        emissionMissed = false
        finished(.generic, elm)
    }

    private func fullScan() async {
        guard let elm = obd.elm, !busy else { return }
        let diag = Diagnostics(elm: elm)
        error = nil
        busy = true
        progress = (0, ECU.egmp.count)
        defer {
            busy = false
            progress = nil
        }
        do {
            let found = try await diag.scanCodes { i, n in await MainActor.run { progress = (i, n) } }
            let codes = await readEmission(diag)
            guard obd.elm === elm else { return }
            modules = found
            emission = codes ?? []
            emissionMissed = codes == nil
            finished(.full, elm)
        } catch {
            self.error = (error as? OBDError)?.description.capitalizingFirst ?? error.localizedDescription
        }
    }

    /// Just the ICCU, the BMS and the VCU.
    private func quickScan() async {
        guard let elm = obd.elm, !busy else { return }
        error = nil
        busy = true
        progress = (0, Diagnostics.twelveVoltModules.count)
        defer {
            busy = false
            progress = nil
        }
        do {
            let found = try await Diagnostics(elm: elm).scanCodes(Diagnostics.twelveVoltModules) { i, n in await MainActor.run { progress = (i, n) } }
            guard obd.elm === elm else { return }
            modules = found
            emission = []
            emissionMissed = false
            finished(.twelveVolt, elm)
        } catch {
            self.error = (error as? OBDError)?.description.capitalizingFirst ?? error.localizedDescription
        }
    }

    private func clear(_ ecus: [ECU], emission clearEmission: Bool = false) async {
        guard let elm = obd.elm, elm === session else { return reset() }
        if let kmh = await obd.speedNow(), kmh > 0 {
            error = "Stop the car before clearing codes."
            return
        }
        let diag = Diagnostics(elm: elm)
        var failed: [String] = []
        // What each module says straight after, for the code history.
        var after: [Diagnostics.ModuleCodes] = []
        for ecu in ecus {
            do {
                try await diag.clear(ecu)
                let reply = try? await diag.troubleCodes(ecu)
                if let reply { after.append(Diagnostics.ModuleCodes(ecu: ecu, codes: reply, unreadable: false)) }
                let left = reply ?? []
                if let i = modules.firstIndex(where: { $0.ecu == ecu }) { modules[i].codes = left }
            } catch {
                failed.append(ecu.name)
            }
        }
        var emissionFailed = false
        var emissionAfter: [TroubleCode]?
        if clearEmission {
            do {
                try await diag.clearEmissionCodes()
            } catch {
                emissionFailed = true
            }
            if let found = try? await diag.emissionCodes() {
                emission = found
                emissionAfter = found
            }
        }
        if !after.isEmpty || emissionAfter != nil, obd.elm === elm { monitor.keep(modules: after, emission: emissionAfter, cleared: true) }
        if !failed.isEmpty {
            error = "Couldn't clear: \(failed.joined(separator: ", ")). Some modules only clear with the car in ready mode."
        } else if emissionFailed {
            error = "Couldn't clear the emission codes. The car must be switched on, with the engine off."
        } else {
            error = nil
        }
    }

    /// Brakes and stability (IEB/ESC), and airbags (SRS).
    private static let safety: Set<UInt16> = [0x7D1, 0x7D2]

    /// The emission codes, or nil with `error` set when the car didn't answer.
    private func readEmission(_ diag: Diagnostics) async -> [TroubleCode]? {
        do {
            return try await diag.emissionCodes()
        } catch {
            self.error = (error as? OBDError)?.description.capitalizingFirst ?? error.localizedDescription
            return nil
        }
    }
}

/// The code list as text, to save to Files or send.
private struct CodeListSheet: View {
    @Environment(\.dismiss) private var dismiss
    let text: String
    @State private var file: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .navigationTitle("Code list")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if let file { ShareLink(item: file) { Label("Save or share", systemImage: "square.and.arrow.up") } }
                }
            }
            .task {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_GB")
                f.dateFormat = "yyyy-MM-dd HHmm"
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("Trouble codes \(f.string(from: Date())).txt")
                if (try? Data(text.utf8).write(to: url, options: .atomic)) != nil { file = url }
            }
        }
    }
}

private struct CodeRow: View {
    let code: TroubleCode
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: code.isActive ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(code.isActive ? .red : .orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(code.displayCode).font(.body.monospaced().weight(.semibold))
                    Text(code.meaning ?? TroubleCode.unknownMeaning)
                        .font(.subheadline)
                    Text(code.activityText)
                        .font(.caption.weight(code.isActive ? .semibold : .regular))
                        .foregroundStyle(code.isActive ? .red : .secondary)
                }
            }
        }
        .foregroundStyle(.primary)
    }
}

private struct CodeDetail: View {
    @Environment(OBDService.self) private var obd
    @Environment(\.dismiss) private var dismiss
    let code: TroubleCode
    @State private var snapshot: [UInt8]?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Code", value: code.displayCode)
                    LabeledContent("System", value: code.system)
                    LabeledContent("Module", value: ECU.named(code.ecuHeader).name)
                    LabeledContent("Status", value: code.stateText.capitalizingFirst)
                    LabeledContent("Now", value: code.activityText)
                    Text(code.meaning ?? TroubleCode.unknownMeaning)
                } footer: {
                    Text("A dealer has the full descriptions. Searching for your car's model with \"\(code.code)\" finds owners' experiences.")
                }
                if !code.raw.isEmpty {
                    Section {
                        if let snapshot {
                            Text(snapshot.isEmpty ? "No snapshot stored." : ISOTP.hex(snapshot))
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                        } else {
                            Button {
                                Task { await load() }
                            } label: {
                                HStack {
                                    Text("Read Snapshot Data")
                                    Spacer()
                                    if loading { ProgressView() }
                                }
                            }
                        }
                    } header: {
                        Text("Freeze frame")
                    } footer: {
                        Text("What the module recorded when the fault happened. The layout is the manufacturer's own, so it's shown as raw bytes.")
                    }
                }
            }
            .navigationTitle(code.displayCode)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        guard let elm = obd.elm else { return }
        loading = true
        snapshot = (try? await Diagnostics(elm: elm).snapshot(code)) ?? []
        loading = false
    }
}

/// VIN, the modules fitted, what each reports about itself, and the standard PIDs the car supports.
struct ModulesView: View {
    @Environment(OBDService.self) private var obd
    @State private var vin: String?
    @State private var modules: [ECU] = []
    @State private var identities: [UInt16: ECUIdentity] = [:]
    @State private var pids: [UInt8] = []
    @State private var progress: (Int, Int)?
    @State private var done = false
    @State private var error: String?
    @State private var confirmScan = false
    @State private var speedUnknown = false

    var body: some View {
        List {
            NotConnectedHint()
            Section {
                Button {
                    Task { await ask() }
                } label: {
                    HStack {
                        Label(done ? "Read Again" : "Read Modules", systemImage: "cpu")
                        Spacer()
                        if progress != nil { ProgressView() }
                    }
                }
                .disabled(obd.carState != .connected || progress != nil)
                if let progress {
                    ProgressView(value: Double(progress.0), total: Double(max(progress.1, 1)))
                }
                if let error {
                    Text(error).foregroundStyle(.orange).font(.footnote)
                }
                if let adapter = obd.adapterVersion {
                    LabeledContent("Adapter", value: adapter)
                }
                if let vin {
                    LabeledContent("VIN") { Text(vin).font(.body.monospaced()).textSelection(.enabled) }
                }
            }
            if !modules.isEmpty {
                Section("\(modules.count) modules answered") {
                    ForEach(modules) { ecu in
                        DisclosureGroup {
                            let fields = identities[ecu.header]?.fields ?? []
                            if fields.isEmpty {
                                Text("No identifiers reported").foregroundStyle(.secondary)
                            }
                            ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                                LabeledContent(field.0) {
                                    Text(field.1).font(.footnote.monospaced()).textSelection(.enabled)
                                }
                            }
                        } label: {
                            LabeledContent(ecu.name, value: ecu.address)
                        }
                    }
                }
            }
            if !pids.isEmpty {
                Section {
                    Text(pids.map { String(format: "%02X", $0) }.joined(separator: " "))
                        .font(.footnote.monospaced())
                } header: {
                    Text("Standard OBD-II PIDs supported")
                } footer: {
                    Text("Electric cars report only a few standard values; their own data is in All sensors.")
                }
            }
        }
        .navigationTitle("Modules & VIN")
        .confirmationDialog("Is the car parked?", isPresented: $confirmScan, titleVisibility: .visible) {
            Button("It's parked: read every module") { Task { await read() } }
        } message: {
            Text((speedUnknown ? ScanSafety.speedUnknown + " " : "") + ScanSafety.before + "\n\n" + ScanSafety.warnings)
        }
    }

    private func ask() async {
        error = nil
        let kmh = await obd.speedNow()
        if let kmh, kmh > 0 {
            error = ScanSafety.moving
            return
        }
        speedUnknown = kmh == nil
        confirmScan = true
    }

    private func read() async {
        guard let elm = obd.elm else { return }
        let diag = Diagnostics(elm: elm)
        progress = (0, ECU.egmp.count)
        defer { progress = nil }
        vin = await diag.vin()
        modules = (try? await diag.scan { i, n in await MainActor.run { progress = (i, n) } }) ?? []
        for (i, ecu) in modules.enumerated() {
            progress = (i + 1, modules.count)
            identities[ecu.header] = await diag.identity(ecu)
            if vin == nil, let v = identities[ecu.header]?.fields.first(where: { $0.0 == "VIN" })?.1 { vin = v }
        }
        pids = await diag.supportedPIDs().filter { $0 % 0x20 != 0 }.sorted()
        done = true
    }
}
