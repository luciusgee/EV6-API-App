import Foundation
import Observation
import PreconditionKit

/// Watches the 12 V system while a screen shows it: the voltage at the OBD port from the adapter (which
/// works with the car silent), together with the car's own readings when it answers, and the diagnosis
/// worked out from them.
@MainActor
@Observable
final class TwelveVoltMonitor {
    /// What the user says about how long the car has been off. The app can't know: the car may have been
    /// used without it.
    enum Rest: String, CaseIterable, Identifiable {
        case notSure, recently, hours

        var id: String { rawValue }

        var title: String {
            switch self {
            case .notSure: return "Not sure"
            case .recently: return "Under 3 hours"
            case .hours: return "Over 3 hours"
            }
        }

        var seconds: Double? {
            switch self {
            case .notSure: return nil
            case .recently: return 0
            case .hours: return TwelveVoltLimits.restedAfter
            }
        }
    }

    private(set) var samples: [TwelveVoltSample] = []
    private(set) var analysis: TwelveVoltAnalysis?
    /// Nil until read.
    private(set) var codes: [TroubleCode]?
    private(set) var readingCodes = false
    private(set) var codesError: String?
    /// The adapter answered ATRV with "?".
    private(set) var portUnsupported = false
    private(set) var startTest: StartUpTest?
    var rest: Rest = .notSure { didSet { judge() } }

    private let obd: OBDService
    private let store = TwelveVoltStore.shared
    /// The demo car's earlier visits: made up, never saved.
    private var demoHistory: [TwelveVoltSnapshot] = []
    /// The screens showing it, and how often each wants a reading.
    @ObservationIgnored private var screens: [String: TimeInterval] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var testLoop: Task<Void, Never>?
    /// The connection the samples belong to.
    @ObservationIgnored private var session: ELM327?
    /// This connection's snapshots: one with the car off, one with it on.
    @ObservationIgnored private var snapshotIDs: [Bool: UUID] = [:]
    @ObservationIgnored private var savedAt: Date?
    @ObservationIgnored private var probedAt: Date?

    /// About a quarter of an hour at one a second.
    static let sampleLimit = 900

    init(obd: OBDService) {
        self.obd = obd
    }

    var latest: TwelveVoltSample? { samples.last }
    var iccuUnsupported: Bool { obd.iccu == .unsupported }

    /// The car the readings belong to. A silent car can't say who it is: it's taken to be the last one.
    var car: String { Preferences.shared.vin ?? Preferences.shared.modelId }

    var history: [TwelveVoltSnapshot] {
        obd.demo != nil ? demoHistory : store.history(car: car)
    }

    // MARK: Watching

    func want(_ screen: String, every seconds: TimeInterval) {
        screens[screen] = seconds
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                guard !Task.isCancelled, let wait = self.screens.values.min() else { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    func release(_ screen: String) {
        screens[screen] = nil
        if screens.isEmpty {
            loop?.cancel()
            loop = nil
        }
    }

    private func newSession(_ elm: ELM327?) {
        session = elm
        samples = []
        analysis = nil
        codes = nil
        codesError = nil
        portUnsupported = false
        snapshotIDs = [:]
        savedAt = nil
        probedAt = nil
        cancelStartTest()
        demoHistory = obd.demo != nil ? obd.demoScenario.history(now: Date(), car: car) : []
        rest = obd.demo != nil && obd.demoScenario.offFor != nil ? .hours : .notSure
    }

    /// One reading. Leaves the adapter alone while a run is being timed or the start-up test has it.
    private func tick() async {
        if session !== obd.elm { newSession(obd.elm) }
        guard let elm = obd.elm, obd.run == nil, startTest == nil || testLoop == nil else { return }
        let state = obd.carState
        guard state != .connecting, state != .disconnected else { return }
        if obd.iccu == .asleep, state == .connected, Date().timeIntervalSince(probedAt ?? .distantPast) > 20 {
            probedAt = Date()
            await obd.probeICCU()
        }
        var port: Double?
        if !portUnsupported {
            do {
                port = try await elm.readVoltage()
                // Only "?" from an adapter that has never managed it counts as unsupported.
                if port == nil, !samples.contains(where: { $0.portVolts != nil }) { portUnsupported = true }
            } catch {
                port = nil
            }
        }
        guard !Task.isCancelled, session === elm, obd.elm === elm else { return }
        let values = obd.carState == .connected ? obd.fresh(TwelveVoltSample.sensorIDs) : [:]
        var power: CarPower?
        if values.isEmpty {
            // Answering, but nothing about 12 V: not enough to call it asleep.
            if case .noAnswer = obd.carState { power = .asleep } else { power = .unknown }
        }
        guard !values.isEmpty || port != nil else { return judge() }
        add(TwelveVoltSample(at: Date(), values: values, portVolts: port, power: power))
    }

    private func add(_ sample: TwelveVoltSample) {
        samples.append(sample)
        if samples.count > Self.sampleLimit { samples.removeFirst(samples.count - Self.sampleLimit) }
        judge()
        save(sample)
    }

    private func judge() {
        guard session != nil else { return }
        analysis = TwelveVoltAnalysis(
            samples: samples, now: Date(), offFor: rest.seconds, codes: codes,
            history: history.filter { !snapshotIDs.values.contains($0.id) },
            startLowestVolts: startTest?.lowestVolts, iccuUnsupported: iccuUnsupported
        )
    }

    /// Keeps this visit's snapshot up to date, every quarter of a minute once there's a trend. Never the
    /// demo car's.
    private func save(_ sample: TwelveVoltSample, force: Bool = false) {
        guard obd.demo == nil, let analysis, sample.power != .unknown, samples.count >= 5 || force else { return }
        guard force || Date().timeIntervalSince(savedAt ?? .distantPast) >= 15 else { return }
        savedAt = Date()
        let off = sample.power.isOff
        let id = snapshotIDs[off] ?? UUID()
        snapshotIDs[off] = id
        let rested: Bool? = off ? (rest == .notSure ? nil : rest == .hours && sample.power == .asleep) : nil
        var snapshot = TwelveVoltSnapshot(
            date: store.snapshots.first { $0.id == id }?.date ?? sample.at, car: car, sample: sample, rested: rested,
            verdict: analysis.verdict, startLowestVolts: startTest?.lowestVolts, odometerKm: obd.latest["odometer"]
        )
        snapshot.id = id
        store.upsert(snapshot)
    }

    // MARK: Codes

    /// The modules that look after the 12 V system and charging. Reads only.
    func readCodes() async {
        guard let elm = obd.elm, obd.carState == .connected, !readingCodes else { return }
        readingCodes = true
        codesError = nil
        defer { readingCodes = false }
        do {
            let found = try await Diagnostics(elm: elm).twelveVoltCodes()
            guard session === elm else { return }
            codes = found
        } catch {
            guard session === elm else { return }
            codesError = (error as? OBDError)?.description.capitalizingFirst ?? error.localizedDescription
        }
        judge()
    }

    // MARK: Start-up test

    /// The car must be off, or there's no start to measure.
    var canTestStart: Bool {
        obd.elm != nil && !portUnsupported && latest?.portVolts != nil && latest?.power.isOff == true
    }

    /// Samples the port voltage as fast as the adapter allows. The car's modules aren't asked anything
    /// until the voltage moves, so the test doesn't wake it.
    func beginStartTest() {
        guard let elm = obd.elm, testLoop == nil else { return }
        startTest = StartUpTest()
        obd.pauseLive()
        ScreenAwake.hold("start-test")
        testLoop = Task { [weak self] in
            var askedAt = Date.distantPast
            while !Task.isCancelled {
                guard let self, self.obd.elm === elm, let test = self.startTest, test.phase != .finished else { break }
                if case .tooWeak = test.phase { break }
                if let volts = try? await elm.readVoltage() {
                    guard !Task.isCancelled else { break }
                    self.startTest?.add(at: Date(), volts: volts)
                } else {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                // Now and then while waiting, in case the drop was too quick to see.
                let phase = self.startTest?.phase
                let every: TimeInterval = phase == .starting ? 0.5 : 3
                if phase == .starting || phase == .waiting, Date().timeIntervalSince(askedAt) > every {
                    askedAt = Date()
                    if await Self.isReady(elm), !Task.isCancelled { self.startTest?.ready(at: Date()) }
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.endStartTest()
        }
    }

    /// Reads just the two pages that say READY.
    private static func isReady(_ elm: ELM327) async -> Bool {
        guard (try? await elm.initialiseIfNeeded()) != nil else { return false }
        let sensors = EGMPSensors.all.filter { ["hvRelay", "bmsIgnition", "ignition"].contains($0.id) }
        var values: [String: Double] = [:]
        for request in LivePoller.requests(for: sensors) {
            guard let data = try? await elm.read(request) else { return false }
            values.merge(Sensor.decode(sensors, request: request, data: data)) { $1 }
        }
        return CarPower(values: values) == .ready
    }

    private func endStartTest() {
        testLoop = nil
        ScreenAwake.release("start-test")
        obd.resumeLive()
        judge()
        // Kept with the visit it was measured on.
        if startTest?.lowestVolts != nil, let sample = samples.last(where: { $0.power.isOff }) { save(sample, force: true) }
        // The car was off when the adapter connected: meet it now.
        if obd.carState != .connected { Task { await obd.retryCar() } }
    }

    func cancelStartTest() {
        let running = testLoop != nil
        testLoop?.cancel()
        testLoop = nil
        startTest = nil
        if running {
            ScreenAwake.release("start-test")
            obd.resumeLive()
        }
    }

    var startTestRunning: Bool { testLoop != nil }

    /// Presses the demo car's Start button.
    func pressDemoStart() {
        obd.demo?.car.startsAt = Date()
    }
}
