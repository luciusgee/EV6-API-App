import PhotosUI
import PreconditionKit
import SwiftUI

private func stamp(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

// MARK: - Cards on the 12 V screen

/// Which battery is fitted, its load tests, and buttons to add more.
struct BatteryRecordsCard: View {
    @Environment(TwelveVoltMonitor.self) private var monitor
    @State private var battery: FittedBattery?
    @State private var test: LoadTest?

    var body: some View {
        let log = monitor.log
        Card("Battery and load tests") {
            ForEach(log.batteries.reversed()) { b in
                row("Fitted: \(b.name)", stamp(b.date), "minus.plus.batteryblock.fill") { battery = b }
            }
            if let words = monitor.learning.words {
                Label(words, systemImage: "hourglass")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(log.loadTests.reversed()) { t in
                let whose = log.batteryLabel(at: t.date).map { " · " + $0 } ?? ""
                row("Load test: \(t.verdict.words)", "\(stamp(t.date))\(whose)\n\(t.figures)", t.verdict.failed ? "xmark.seal.fill" : "checkmark.seal") { test = t }
            }
            if !log.loadTests.isEmpty {
                Text(LoadTest.note).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Battery replaced") { battery = FittedBattery(car: monitor.car, date: Date(), make: "", model: "") }
                Button("Add a load test") { test = LoadTest(car: monitor.car, date: Date(), verdict: .good) }
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
        }
        .sheet(item: $battery) { BatteryForm(battery: $0) }
        .sheet(item: $test) { LoadTestForm(test: $0) }
    }

    private func row(_ title: String, _ detail: String, _ icon: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Times it wouldn't start, and the way into the guide for when it won't.
struct IncidentsCard: View {
    @Environment(TwelveVoltMonitor.self) private var monitor
    @State private var guide = false
    @State private var editing: StartIncident?

    var body: some View {
        Card("When it won't start") {
            Button { guide = true } label: {
                Label("It won't start", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .foregroundStyle(Color.black)
            ForEach(monitor.log.incidents.reversed()) { i in
                Button { editing = i } label: {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stamp(i.date)).font(.subheadline.weight(.semibold))
                            Text([i.readings.first?.words, i.outcome == .unknown ? nil : i.outcome.words].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button("Add one from earlier") { editing = StartIncident(car: monitor.car, date: Date(), addedLater: true) }
                .font(.subheadline)
        }
        .fullScreenCover(isPresented: $guide) { WontStartView() }
        .sheet(item: $editing) { IncidentForm(incident: $0) }
    }
}

/// Shown only while the car is plugged in and charging.
struct ChargingCheckCard: View {
    let check: ChargingCheck

    private var color: Color {
        switch check {
        case .toppingUp, .resting: return .green
        case .notNow, .notConfirmed: return .gray
        }
    }

    var body: some View {
        Card("Is charging topping up the 12 V too?") {
            Label(check.title, systemImage: color == .green ? "checkmark.circle.fill" : "questionmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color == .green ? .green : .primary)
            Text(check.detail).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Forms

private struct BatteryForm: View {
    @Environment(TwelveVoltMonitor.self) private var monitor
    @Environment(\.dismiss) private var dismiss
    @State var battery: FittedBattery
    @State private var confirmDelete = false

    private var exists: Bool { monitor.log.batteries.contains { $0.id == battery.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Fitted", selection: $battery.date, in: ...Date())
                    TextField("Make", text: $battery.make)
                    TextField("Model", text: $battery.model)
                } footer: {
                    Text("Readings from this time on are the new battery's, compared only with each other. Earlier ones stay in the history as the previous battery's.")
                }
                Section {
                } footer: {
                    Text("For a while afterwards the car may not show a charge %, and the ICCU's output can be lower than before. \(BatteryLearning.learningText).\n\n\(CodeHistory.saveFirst)")
                }
                if exists {
                    Button("Delete this battery", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle("Battery replaced")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        monitor.editLog { $0.batteries = TwelveVoltLog.upserting(battery, in: $0.batteries) }
                        dismiss()
                    }
                }
            }
            .confirmationDialog("Delete this battery? The readings are kept.", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    let id = battery.id
                    monitor.editLog { log in log.batteries.removeAll { $0.id == id } }
                    dismiss()
                }
            }
        }
    }
}

private struct LoadTestForm: View {
    @Environment(TwelveVoltMonitor.self) private var monitor
    @Environment(\.dismiss) private var dismiss
    @State var test: LoadTest
    @State private var picked: PhotosPickerItem?
    /// Photos saved while this form is open: only the one kept outlives it.
    @State private var added: [String] = []
    @State private var photoError = false
    @State private var confirmDelete = false
    @State private var loadingPhoto = false
    /// Chosen by the owner, never assumed: a pass counts as evidence.
    @State private var verdict: LoadTest.Verdict?

    private var stored: LoadTest? { monitor.log.loadTests.first { $0.id == test.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Tested", selection: $test.date, in: ...Date())
                    Picker("Result", selection: $verdict) {
                        Text("Choose").tag(LoadTest.Verdict?.none)
                        ForEach(LoadTest.Verdict.allCases) { Text($0.words).tag(LoadTest.Verdict?.some($0)) }
                    }
                    Toggle("Tested off the car", isOn: $test.offCar)
                    if let whose = monitor.log.batteryLabel(at: test.date) {
                        LabeledContent("Battery", value: whose)
                    }
                } footer: {
                    Text("The battery is worked out from the date and time: a test from before a new one was fitted is the previous battery's.")
                }
                Section {
                    number("Voltage", "V", $test.volts)
                    number("Measured CCA", "A", $test.measuredCCA)
                    number("Rated CCA", "A", $test.ratedCCA)
                    number("Health", "%", $test.healthPercent)
                    number("Resistance", "mΩ", $test.milliohms)
                } header: {
                    Text("Figures")
                } footer: {
                    Text("Leave blank anything the tester didn't show. " + LoadTest.note)
                }
                Section("Photo") {
                    if let image = TwelveVoltLogStore.photo(test.photo) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260)
                        Button("Remove the photo", role: .destructive) { test.photo = nil }
                    }
                    PhotosPicker(test.photo == nil ? "Add a photo" : "Change the photo", selection: $picked, matching: .images)
                    if photoError { Text("That photo couldn't be read.").font(.footnote).foregroundStyle(.orange) }
                }
                if stored != nil {
                    Button("Delete this load test", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle("Load test")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        added.forEach { TwelveVoltLogStore.deletePhoto($0) }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) { 
                    Button("Save") {
                        // A figure still being typed only counts once its field lets go.
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        Task {
                            try? await Task.sleep(for: .milliseconds(100))
                            save()
                        }
                    }
                    .disabled(verdict == nil || loadingPhoto)
                }
            }
            .onAppear { if verdict == nil { verdict = stored?.verdict } }
            .onChange(of: picked) {
                guard let item = picked else { return }
                loadingPhoto = true
                Task {
                    defer { loadingPhoto = false }
                    let data = try? await item.loadTransferable(type: Data.self)
                    if let data, let name = TwelveVoltLogStore.save(photo: data) {
                        added.append(name)
                        test.photo = name
                        photoError = false
                    } else {
                        photoError = true
                    }
                }
            }
            .confirmationDialog("Delete this load test?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    let id = test.id
                    TwelveVoltLogStore.deletePhoto(stored?.photo)
                    added.forEach { TwelveVoltLogStore.deletePhoto($0) }
                    monitor.editLog { log in log.loadTests.removeAll { $0.id == id } }
                    dismiss()
                }
            }
        }
    }

    private func save() {
        guard let verdict else { return }
        test.verdict = verdict
        let old = stored?.photo
        for name in added + [old].compactMap({ $0 }) where name != test.photo { TwelveVoltLogStore.deletePhoto(name) }
        monitor.editLog { $0.loadTests = TwelveVoltLog.upserting(test, in: $0.loadTests) }
        dismiss()
    }

    private func number(_ title: String, _ unit: String, _ value: Binding<Double?>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("–", value: value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 110)
            Text(unit).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
        }
    }
}

struct IncidentForm: View {
    @Environment(TwelveVoltMonitor.self) private var monitor
    @Environment(\.dismiss) private var dismiss
    @State var incident: StartIncident
    @State private var confirmDelete = false

    private var exists: Bool { monitor.log.incidents.contains { $0.id == incident.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("When", selection: $incident.date, in: ...Date())
                    Picker("How it ended", selection: $incident.outcome) {
                        ForEach(StartIncident.Outcome.allCases) { Text($0.words).tag($0) }
                    }
                    when("Last charge", $incident.lastCharge)
                    when("Last drive", $incident.lastDrive)
                    TextField("Notes", text: $incident.notes, axis: .vertical)
                } footer: {
                    Text("The last charge and drive are the latest the app saw. Correct them if you know better.")
                }
                if !incident.readings.isEmpty {
                    Section("Voltage") {
                        ForEach(Array(incident.readings.prefix(12).enumerated()), id: \.offset) { item in
                            LabeledContent(item.element.date.formatted(date: .omitted, time: .standard), value: item.element.words)
                                .font(.subheadline)
                        }
                    }
                }
                if let codes = incident.codes {
                    Section("Codes read") {
                        if codes.isEmpty { Text(incident.silentModules.isEmpty ? "None." : "None from the modules that answered.") }
                        ForEach(codes) { c in Text("\(c.displayCode): \(c.meaning ?? TroubleCode.unknownMeaning)").font(.subheadline) }
                        if !incident.silentModules.isEmpty {
                            Text("Not checked: " + incident.silentModules.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if exists {
                    Button("Delete this incident", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle("Wouldn't start")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        monitor.editLog { $0.incidents = TwelveVoltLog.upserting(incident, in: $0.incidents) }
                        dismiss()
                    }
                }
            }
            .confirmationDialog("Delete this incident?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    let id = incident.id
                    monitor.editLog { log in log.incidents.removeAll { $0.id == id } }
                    dismiss()
                }
            }
        }
    }

    @ViewBuilder
    private func when(_ title: String, _ date: Binding<Date?>) -> some View {
        Toggle(title + (date.wrappedValue == nil ? ": not known" : ""), isOn: Binding(get: { date.wrappedValue != nil }, set: { date.wrappedValue = $0 ? incident.date : nil }))
        if let value = date.wrappedValue {
            DatePicker("At", selection: Binding(get: { value }, set: { date.wrappedValue = $0 }), in: ...Date())
        }
    }
}

// MARK: - Codes over time

struct CodeHistoryRow: View {
    let item: CodeHistory

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.code.displayCode).font(.body.monospaced().weight(.semibold))
            Text(item.code.meaning ?? TroubleCode.unknownMeaning).font(.subheadline)
            Text(ECU.named(item.code.ecuHeader).name).font(.caption).foregroundStyle(.secondary)
            if let gone = item.goneBy {
                Text("No longer present: last seen \(stamp(item.lastSeen)), gone by \(stamp(gone))" + item.goneWhy)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            } else {
                Text("Present when last checked, \(stamp(item.checked))" + (item.firstSeen < item.lastSeen ? ". First seen \(stamp(item.firstSeen))" : ""))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            }
        }
    }
}

struct CodeHistoryView: View {
    @Environment(TwelveVoltMonitor.self) private var monitor
    @State private var adding = false

    var body: some View {
        let all = monitor.codeHistory
        let scans = monitor.log.scans
        List {
            let present = all.filter(\.isPresent), gone = all.filter { !$0.isPresent }
            if all.isEmpty {
                Text(scans.isEmpty ? "No scans kept yet. Scan from the Codes tab, or add a code you've seen before." : "No codes in any scan so far.")
                    .foregroundStyle(.secondary)
            }
            if !present.isEmpty { Section("Present when last checked") { ForEach(present) { CodeHistoryRow(item: $0) } } }
            if !gone.isEmpty { Section("No longer present") { ForEach(gone) { CodeHistoryRow(item: $0) } } }
            if !scans.isEmpty {
                Section {
                    ForEach(scans.suffix(40).reversed()) { scan in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stamp(scan.date)).font(.subheadline)
                            Text((scan.addedByHand ? "Added by hand" : "\(scan.answered.count) module\(scan.answered.count == 1 ? "" : "s") answered") + ": "
                                + (scan.codes.isEmpty ? "no codes" : scan.codes.map(\.displayCode).joined(separator: ", ")))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        let shown = Array(scans.suffix(40).reversed())
                        let ids = Set(offsets.map { shown[$0].id })
                        monitor.editLog { log in log.scans.removeAll { ids.contains($0.id) } }
                    }
                } header: {
                    Text("Scans")
                } footer: {
                    Text("A code only counts as gone when its own module answered without it. " + CodeHistory.saveFirst)
                }
            }
        }
        .navigationTitle("Code history")
        .toolbar { Button { adding = true } label: { Label("Add a past code", systemImage: "plus") } }
        .sheet(isPresented: $adding) { PastCodeForm() }
    }
}

/// A code seen before the app kept scans, or with another scanner.
private struct PastCodeForm: View {
    @Environment(TwelveVoltMonitor.self) private var monitor
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var header = ECU.vcms
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Code, such as P0D94-92", text: $text)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Picker("Module", selection: $header) {
                        ForEach(ECU.egmp) { Text($0.name).tag($0.header) }
                    }
                    DatePicker("Seen", selection: $date, in: ...Date())
                } footer: {
                    Text(text.isEmpty || CodeHistory.parse(text) != nil ? "It's marked as added by hand in the report." : "That isn't a trouble code. They look like P0D94 or P0D94-92.")
                }
            }
            .navigationTitle("Add a past code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let p = CodeHistory.parse(text) else { return }
                        let code = TroubleCode(code: p.code, failureType: p.failureType, ecuHeader: header)
                        let scan = CodeScan(car: monitor.car, date: date, answered: [], codes: [code], addedByHand: true)
                        monitor.editLog { $0.add(scan) }
                        dismiss()
                    }
                    .disabled(CodeHistory.parse(text) == nil)
                }
            }
        }
    }
}
