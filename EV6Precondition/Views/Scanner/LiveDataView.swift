import Charts
import PreconditionKit
import SwiftUI

/// Graphs of the sensors you pick, with recording to CSV.
struct LiveDataView: View {
    @Environment(OBDService.self) private var obd
    @Environment(Preferences.self) private var prefs
    // Each platform keeps its own picks, so switching car type doesn't count ids the picker can't show.
    @AppStorage("liveSensors") private var egmpSelection = "power,speed,socBMS,battMax"
    @AppStorage("liveSensorsGeneric") private var genericSelection = "speed,rpm,coolant,throttle"
    @AppStorage("liveWindow") private var window = 120.0
    @State private var picking = false
    @State private var saved: URL?
    @State private var showingPro = false
    @Environment(Store.self) private var store

    private var selection: Binding<String> {
        prefs.platform == .generic ? $genericSelection : $egmpSelection
    }

    private var ids: [String] { selection.wrappedValue.split(separator: ",").map(String.init).filter { obd.sensor($0) != nil } }

    var body: some View {
        List {
            NotConnectedHint()
            Section {
                Picker("Window", selection: $window) {
                    Text("30 s").tag(30.0)
                    Text("2 min").tag(120.0)
                    Text("5 min").tag(300.0)
                }
                .pickerStyle(.segmented)
            }
            ForEach(ids.compactMap(obd.sensor)) { sensor in
                Section {
                    SensorChart(sensor: sensor, points: obd.history[sensor.id] ?? [], window: window, miles: prefs.useMiles)
                        .frame(height: 150)
                        .padding(.vertical, 6)
                } header: {
                    HStack {
                        Text(sensor.name)
                        Spacer()
                        Text(sensor.display(obd.latest[sensor.id], miles: prefs.useMiles))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                }
            }
            if let recording = obd.recording {
                Section {
                    Label(String(format: "Recording · %.0f s · %d rows", recording.duration, recording.rows), systemImage: "record.circle")
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse)
                }
            }
            if let saved {
                Section {
                    ShareLink(item: saved) { Label("Share \(saved.lastPathComponent)", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle("Live data")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    picking = true
                } label: {
                    Label("Sensors", systemImage: "slider.horizontal.3")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if obd.recording == nil {
                    Button {
                        if !store.isPro {
                            showingPro = true
                            return
                        }
                        saved = nil
                        obd.startRecording(ids)
                    } label: {
                        Label("Record", systemImage: "record.circle")
                    }
                    .disabled(obd.carState != .connected)
                } else {
                    Button {
                        saved = obd.stopRecording()
                    } label: {
                        Label("Stop", systemImage: "stop.circle.fill").foregroundStyle(.red)
                    }
                }
            }
        }
        .sheet(isPresented: $picking) {
            SensorPicker(selection: selection)
        }
        .sheet(isPresented: $showingPro) { ProSheet() }
        .liveSensors(ids, screen: "live")
    }
}

struct SensorChart: View {
    let sensor: Sensor
    let points: [(Date, Double)]
    let window: TimeInterval
    let miles: Bool

    private var shown: [(Date, Double)] {
        guard let last = points.last?.0 else { return [] }
        let convert = miles && sensor.unit == "km/h"
        return points.filter { last.timeIntervalSince($0.0) <= window }.map { (t, v) in (t, convert ? v / DisplayText.kmPerMile : v) }
    }

    private struct Point: Identifiable {
        let id: Int
        let at: Date
        let value: Double
        let stretch: Int
    }

    /// Each unbroken stretch is its own line, so none is drawn across a gap.
    private var marks: [Point] {
        var n = 0
        return Gaps.split(shown.map { ($0.0, $0.1) }).enumerated().flatMap { stretch, list in
            list.map { p in
                n += 1
                return Point(id: n, at: p.at, value: p.value, stretch: stretch)
            }
        }
    }

    var body: some View {
        if shown.count < 2 {
            Text("Waiting for readings…")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Chart(marks) { p in
                LineMark(x: .value("Time", p.at), y: .value(sensor.name, p.value), series: .value("Stretch", p.stretch))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Color.accentColor)
                AreaMark(x: .value("Time", p.at), y: .value(sensor.name, p.value), series: .value("Stretch", p.stretch))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Color.accentColor.opacity(0.12).gradient)
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.minute().second())
                }
            }
            .modifier(ValueAxis(sensor: sensor, values: marks.map(\.value)))
        }
    }
}

/// 12 V sensors get an axis that doesn't blow the last digit up into a dip; the rest scale to fit.
private struct ValueAxis: ViewModifier {
    let sensor: Sensor
    let values: [Double]

    @ViewBuilder
    func body(content: Content) -> some View {
        if sensor.group == .twelveVolt, sensor.unit == "V" {
            content.chartYScale(domain: AxisRange.around(values))
        } else {
            content.chartYScale(domain: .automatic(includesZero: sensor.range.lowerBound <= 0))
        }
    }
}

struct SensorPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(OBDService.self) private var obd
    @Binding var selection: String
    static let limit = 6

    /// Only ids this car knows, so the count, the limit and what's saved match the rows shown.
    private var ids: [String] { selection.split(separator: ",").map(String.init).filter { obd.sensor($0) != nil } }

    var body: some View {
        NavigationStack {
            List {
                ForEach(Sensor.Group.allCases, id: \.self) { group in
                    let sensors = obd.sensors.filter { $0.group == group }
                    if !sensors.isEmpty {
                        Section(group.rawValue) {
                            ForEach(sensors) { sensor in
                                Button {
                                    toggle(sensor.id)
                                } label: {
                                    HStack {
                                        Text(sensor.name).foregroundStyle(.primary)
                                        Spacer()
                                        if ids.contains(sensor.id) {
                                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                        }
                                    }
                                }
                                .disabled(!ids.contains(sensor.id) && ids.count >= Self.limit)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Sensors (\(ids.count) of \(Self.limit))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func toggle(_ id: String) {
        var list = ids
        if let i = list.firstIndex(of: id) { list.remove(at: i) } else { list.append(id) }
        selection = list.joined(separator: ",")
    }
}

/// Every sensor the car reports, grouped, updating live.
struct AllSensorsView: View {
    @Environment(OBDService.self) private var obd
    @Environment(Preferences.self) private var prefs
    @State private var search = ""

    private var sensors: [Sensor] {
        obd.sensors.filter { RawData.matches(search, sensor: $0) }
    }

    var body: some View {
        List {
            NotConnectedHint()
            ForEach(Sensor.Group.allCases, id: \.self) { group in
                let items = sensors.filter { $0.group == group }
                if !items.isEmpty {
                    Section(group.rawValue) {
                        ForEach(items) { sensor in
                            NavigationLink {
                                SensorDetailView(sensor: sensor)
                            } label: {
                                LabeledContent(sensor.name) {
                                    Text(sensor.display(obd.latest[sensor.id], miles: prefs.useMiles))
                                        .monospacedDigit()
                                }
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Name, group, module or DID")
        .navigationTitle("All sensors")
        .liveSensors(obd.sensors.map(\.id), screen: "sensors")
    }
}

struct SensorDetailView: View {
    @Environment(OBDService.self) private var obd
    @Environment(Preferences.self) private var prefs
    let sensor: Sensor

    private var points: [(Date, Double)] { obd.history[sensor.id] ?? [] }

    var body: some View {
        List {
            Section {
                Text(sensor.display(obd.latest[sensor.id], miles: prefs.useMiles))
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
                SensorChart(sensor: sensor, points: points, window: 300, miles: prefs.useMiles)
                    .frame(height: 200)
            }
            Section {
                if let lo = points.map(\.1).min(), let hi = points.map(\.1).max() {
                    LabeledContent("Lowest", value: sensor.display(lo, miles: prefs.useMiles))
                    LabeledContent("Highest", value: sensor.display(hi, miles: prefs.useMiles))
                }
                LabeledContent("Module", value: ECU.named(sensor.request.header).name)
                LabeledContent("Request", value: String(format: "%03X: %@", sensor.request.header, sensor.request.command))
            }
        }
        .navigationTitle(sensor.name)
        .navigationBarTitleDisplayMode(.inline)
        .liveSensors([sensor.id], screen: "detail-\(sensor.id)")
    }
}
