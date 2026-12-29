import PreconditionKit
import SwiftUI
import UIKit

/// Every request the app knows, with the car's latest reply byte for byte. Reads only known requests, and
/// only while it's open.
struct RawDataView: View {
    @Environment(OBDService.self) private var obd
    @Environment(Preferences.self) private var prefs
    @State private var search = ""
    @State private var id = UUID().uuidString
    @State private var module: UInt16?
    @State private var changedOnly = false
    @State private var paused = false
    @State private var exports: [URL] = []
    @State private var exporting = false

    private var requests: [OBDRequest] { RawData.requests(sensors: obd.sensors, egmp: prefs.platform == .egmp) }

    private var modules: [UInt16] {
        var seen = Set<UInt16>()
        return requests.map(\.header).filter { seen.insert($0).inserted }
    }

    private var shown: [OBDRequest] {
        let sensors = obd.sensors
        return requests.filter { r in
            let record = obd.raw[r]
            return (module == nil || r.header == module)
                && (!changedOnly || record?.changed.isEmpty == false)
                && RawData.matches(search, request: r, record: record, sensors: sensors)
        }
    }

    var body: some View {
        List {
            NotConnectedHint()
            Section {
                Picker("Module", selection: $module) {
                    Text("All modules").tag(UInt16?.none)
                    ForEach(modules, id: \.self) { header in
                        Text(name(header)).tag(UInt16?.some(header))
                    }
                }
                Toggle("Changed since last read", isOn: $changedOnly)
            } footer: {
                Text(paused ? "Paused: nothing is being read." : "Only reads, and only requests the app knows.")
            }
            Section {
                ForEach(shown, id: \.self) { request in
                    NavigationLink {
                        RawReplyView(request: request)
                    } label: {
                        RawRow(request: request, record: obd.raw[request])
                    }
                }
                if shown.isEmpty {
                    Text(changedOnly ? "Nothing changed in the last read." : "Nothing matches.").foregroundStyle(.secondary)
                }
            }
        }
        .searchable(text: $search, prompt: "Module, 7E5, E011, name, value or hex")
        .navigationTitle("Raw data")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    paused.toggle()
                    obd.watchRaw(!paused, by: "raw-list-\(id)")
                } label: {
                    Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        let log = await obd.elm?.log ?? []
                        exports = export(log)
                        exporting = true
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(obd.elm == nil)
            }
        }
        .sheet(isPresented: $exporting) {
            NavigationStack {
                List {
                    ShareLink(items: exports) { Label("Share JSON and CSV", systemImage: "square.and.arrow.up") }
                    Text("Every reply read so far, and the last few hundred commands sent to the adapter, with what came back. Your VIN is masked.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .navigationTitle("Export raw data")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { exporting = false } } }
            }
            .presentationDetents([.medium])
        }
        .onAppear { if !paused { obd.watchRaw(true, by: "raw-list-\(id)") } }
        .onChange(of: obd.carState) { _, state in if state == .connected, !paused { obd.watchRaw(true, by: "raw-list-\(id)") } }
        // A detail screen on top watches for itself.
        .onDisappear { obd.watchRaw(false, by: "raw-list-\(id)") }
    }

    private func name(_ header: UInt16) -> String {
        header == OBDRequest.broadcast ? "Standard OBD-II" : ECU.named(header).name
    }

    /// JSON and CSV of everything read, with the VIN masked.
    private func export(_ log: [ELM327.Exchange]) -> [URL] {
        let records = requests.compactMap { obd.raw[$0] }
        let sensors = obd.sensors
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        let base = "\(obd.demo != nil ? "DEMO " : "")Raw data \(f.string(from: Date()))"
        let folder = FileManager.default.temporaryDirectory
        let files = [
            (folder.appendingPathComponent(base + ".json"), RawData.json(records, sensors: sensors, car: prefs.model.fullName, vin: prefs.vin, at: Date(), log: log)),
            (folder.appendingPathComponent(base + ".csv"), Data(RawData.csv(records, sensors: sensors).utf8)),
        ]
        return files.compactMap { url, data in (try? data.write(to: url, options: .atomic)) == nil ? nil : url }
    }
}

private struct RawRow: View {
    let request: OBDRequest
    let record: RawRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(RawData.title(request)).font(.body.monospaced().weight(.semibold))
                Spacer()
                if let record, !record.changed.isEmpty {
                    Text("\(record.changed.count) changed").font(.caption2).foregroundStyle(.orange)
                }
            }
            Text(RawData.moduleName(request)).font(.caption).foregroundStyle(.secondary)
            if let record {
                if record.status == .answered {
                    Text(ISOTP.hex(record.message)).font(.caption2.monospaced()).lineLimit(1).foregroundStyle(.secondary)
                } else {
                    Text(record.statusText).font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text("Not read yet").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }
}

/// One reply in full, and every byte of it read every way.
private struct RawReplyView: View {
    @Environment(OBDService.self) private var obd
    @Environment(Preferences.self) private var prefs
    let request: OBDRequest
    @State private var paused = false
    @State private var copied = false
    @State private var id = UUID().uuidString
    /// Which bytes each sensor reads only depends on the reply's length, so it's worked out when that changes.
    @State private var labels: [Int: [String]] = [:]

    private var record: RawRecord? { obd.raw[request] }
    private var sensors: [Sensor] { obd.sensors.filter { $0.request == request } }

    var body: some View {
        List {
            Section {
                LabeledContent("Module", value: RawData.moduleName(request))
                LabeledContent("Request", value: RawData.title(request))
                if let record {
                    LabeledContent("Result", value: record.statusText)
                    if let at = record.messageAt {
                        LabeledContent("Last reply", value: at.formatted(date: .omitted, time: .standard))
                    }
                    LabeledContent("Took", value: "\(Int((record.seconds * 1000).rounded())) ms")
                }
            }
            if let record, !record.message.isEmpty {
                Section("Whole reply") {
                    Text(ISOTP.hex(record.message)).font(.footnote.monospaced()).textSelection(.enabled)
                    Button(copied ? "Copied" : "Copy") {
                        UIPasteboard.general.string = ISOTP.hex(record.message)
                        copied = true
                    }
                }
                let payload = record.payload
                if !sensors.isEmpty {
                    Section("Decoded") {
                        ForEach(sensors) { s in
                            LabeledContent(s.name) { Text(s.display(s.value(from: payload), miles: prefs.useMiles)).monospacedDigit() }
                        }
                    }
                }
                Section {
                    ForEach(RawData.table(record, sensors: [])) { byte in
                        RawByteRow(byte: byte, labels: byte.labels + (labels[byte.offset] ?? []), changed: record.changed.contains(byte.offset))
                    }
                } header: {
                    Text("Bytes")
                } footer: {
                    Text("Offsets count from the first byte after the identifier. The 16-bit values take the byte and the one after it. A byte with no name is one the app doesn't know.")
                }
            }
        }
        .navigationTitle(RawData.title(request))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    paused.toggle()
                    obd.watchRaw(!paused, by: "raw-reply-\(id)")
                } label: {
                    Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                }
            }
        }
        .onChange(of: record?.payload.count, initial: true) { if let record { relabel(record) } }
        .onAppear { obd.watchRaw(true, by: "raw-reply-\(id)") }
        .onDisappear { obd.watchRaw(false, by: "raw-reply-\(id)") }
    }

    private func relabel(_ record: RawRecord) {
        var out: [Int: [String]] = [:]
        for s in sensors {
            for i in s.bytesUsed(in: record.payload) { out[i, default: []].append(s.name) }
        }
        labels = out
    }
}

private struct RawByteRow: View {
    let byte: RawByte
    let labels: [String]
    let changed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text("\(byte.offset)").frame(width: 26, alignment: .trailing).foregroundStyle(.secondary)
                Text(byte.hex).fontWeight(.bold).foregroundStyle(changed ? .orange : .primary)
                Text(byte.bits).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("\(byte.value)")
                Text("\(byte.s8)").foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Text(labels.isEmpty ? " " : labels.joined(separator: ", "))
                    .font(.caption2)
                    .foregroundStyle(.mint)
                    .padding(.leading, 36)
                Spacer(minLength: 0)
                Text("u16 \(byte.u16.map(String.init) ?? "–")  s16 \(byte.s16.map(String.init) ?? "–")")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote.monospaced())
        .accessibilityElement(children: .combine)
    }
}
