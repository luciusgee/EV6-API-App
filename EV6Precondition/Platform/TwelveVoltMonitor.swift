import Foundation
import Observation
import PreconditionKit

/// Watches the 12 V system while a screen shows it: the voltage at the OBD port from the adapter (which
/// works with the car silent), together with the car's own readings when it answers, and the diagnosis
/// worked out from them.
@MainActor
@Observable
final class TwelveVoltMonitor {
    /// What the user says about how long since the car was driven or charging. The app can't know: either
    /// may have happened without it.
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
    /// The newest sample while it's fresh enough to call "now".
    private(set) var latest: TwelveVoltSample?
    private(set) var analysis: TwelveVoltAnalysis?
    /// Nil until read.
    private(set) var codes: [TroubleCode]?
    /// Modules that didn't give theirs.
    private(set) var silentModules: [String] = []
    private(set) var readingCodes = false
    private(set) var codesError: String?
    /// How far out this adapter's own reading is, learned from the car's.
    private(set) var calibration = PortCalibration()
    @ObservationIgnored private var adapterId: String?
    /// The last state the car itself gave.
    @ObservationIgnored private var lastSeen: (at: Date, power: CarPower)?
    @ObservationIgnored private var lastSeenDemo = false
    @ObservationIgnored private var calibrationSavedAt: Date?
    /// The adapter keeps answering ATRV with "?".
    private(set) var portUnsupported = false
    @ObservationIgnored private var portRefusals = 0
    private(set) var startTest: StartUpTest?
    private(set) var rest: Rest = .notSure { didSet { judge() } }

    /// The owner's answer, from the screen.
    var restChoice: Rest {
        get { rest }
        set {
            if rest == .hours, newValue != .hours { withdrawRest() }
            rest = newValue
        }
    }

    /// Taken back: what this connection saved as a rested reading isn't one.
    private func withdrawRest() {
        guard !sessionIsDemo else { return }
        for s in store.snapshots where visits.all.contains(s.id) && s.restedVolts != nil { store.upsert(s.withoutRest) }
    }

    /// The user says it was charging in the last few hours, for charging the app didn't see. Lapses by itself.
    var markedCharging: Bool {
        get { chargingMark.map { Date().timeIntervalSince($0) < TwelveVoltLimits.restedAfter } ?? false }
        set {
            chargingMark = newValue ? Date() : nil
            if newValue { withdrawRest() }
            judge()
        }
    }
    private var chargingMark: Date?
    /// Whose marks these are.
    @ObservationIgnored private var marksCar = ""
    @ObservationIgnored private var marksAreDemo = false
    /// When the 12 V battery was last seen charging, by driving, a charger or a top-up.
    private(set) var chargedAt: Date?
    @ObservationIgnored private var chargedSavedAt: Date?
    /// The readings from the moment the adapter connected, before anything was asked of the car: the only
    /// ones that can count as rested.
    private var firstReadings: [TwelveVoltSample] {
        obd.firstPortVolts.map { reading in
            let corrected = calibration.corrected(reading.volts)
            return TwelveVoltSample(at: reading.at, power: obd.silentAtFirst ? .asleep : .awake, portVolts: corrected ?? reading.volts, portCalibrated: corrected != nil && calibration.isProven)
        }
    }

    // MARK: Records

    private let logs = TwelveVoltLogStore.shared
    /// The demo car's records: made up, never saved.
    private var demoLog = TwelveVoltLog()

    /// This car's battery changes, load tests, failed starts and code scans.
    var log: TwelveVoltLog { obd.demo != nil ? demoLog : logs.log.car(car) }

    /// Records made while the connected car hadn't said who it is: they follow it once it does.
    @ObservationIgnored private var unclaimed: Set<UUID> = []

    func editLog(_ change: (inout TwelveVoltLog) -> Void) {
        if obd.demo != nil {
            change(&demoLog)
        } else {
            let before = logs.log.ids
            logs.edit(change)
            if obd.elm != nil, obd.vin == nil { unclaimed.formUnion(logs.log.ids.subtracting(before)) }
        }
        judge()
    }

    /// Keeps a scan's result with its date.
    func keep(modules: [Diagnostics.ModuleCodes], emission: [TroubleCode]?, cleared: Bool = false) {
        var scan = CodeScan(car: car, date: Date(), modules: modules, emission: emission)
        if cleared { scan.cleared = true }
        editLog { $0.add(scan) }
    }

    var codeHistory: [CodeHistory] {
        let log = self.log
        return CodeHistory.from(log.scans, batteries: log.batteries)
    }

    /// What to say in place of a missing charge %.
    var learning: BatteryLearning {
        let log = self.log
        // Only the ICCU answering without it counts as missing.
        let seen = log.current(history, now: Date()).last { $0.ldcVolts != nil }
        let missing = latest?.iccu.map { $0.batterySocPercent == nil } ?? seen.map { $0.socPercent == nil } ?? false
        return BatteryLearning.status(battery: log.battery(at: Date()), history: history, missingNow: missing)
    }

    /// Plugged in and charging: is the 12 V battery looked after too?
    var chargingCheck: ChargingCheck? { ChargingCheck.judge(samples, now: Date()) }

    // MARK: It won't start

    /// The incident being recorded.
    private(set) var incidentID: UUID?
    /// The car is locked and waiting: its modules aren't asked anything, so the app doesn't keep it awake.
    private(set) var leavingAlone = false
    @ObservationIgnored private var incidentCodesAt = Date.distantPast

    var incident: StartIncident? { incidentID.flatMap { id in (obd.demo != nil ? demoLog : logs.log).incidents.first { $0.id == id } } }

    /// Starts one, with whatever voltage is already known.
    func beginIncident() {
        guard incidentID == nil else { return }
        var new = StartIncident(car: car, date: Date())
        // Recorded charges don't say which car they were: used only when there's just the one.
        let onlyCar = obd.demo == nil && Set(store.snapshots.map(\.car)).subtracting([car]).isEmpty
        new.lastCharge = [onlyCar ? ChargeStore.shared.sessions.last?.updated : nil, history.last { $0.power == .charging }?.date].compactMap { $0 }.max()
        new.lastDrive = history.last { $0.power == .ready }?.date
        if let sample = latest, let volts = sample.volts {
            new.note(.init(date: sample.at, volts: volts, fromPort: sample.voltsFromPort, checked: sample.portCalibrated))
        } else if let first = obd.firstPortVolts.first, Date().timeIntervalSince(first.at) < 120 {
            new.note(portReading(first))
        }
        incidentID = new.id
        incidentCodesAt = .distantPast
        editLog { $0.incidents.append(new) }
        // Begun before connecting: the car about to answer may not be the last one.
        if obd.demo == nil, obd.vin == nil { unclaimed.insert(new.id) }
    }

    private func portReading(_ raw: (at: Date, volts: Double)) -> StartIncident.Reading {
        let corrected = calibration.corrected(raw.volts)
        return .init(date: raw.at, volts: corrected ?? raw.volts, fromPort: true, checked: corrected != nil && calibration.isProven)
    }

    func editIncident(_ change: (inout StartIncident) -> Void) {
        guard var i = incident else { return }
        let before = i
        change(&i)
        guard i != before else { return }
        editLog { $0.incidents = TwelveVoltLog.upserting(i, in: $0.incidents) }
    }

    /// Stops asking the car anything while it's locked, then goes back to it.
    func leaveAlone(_ on: Bool) {
        guard leavingAlone != on else { return }
        leavingAlone = on
        if on {
            obd.pauseLive()
        } else {
            obd.resumeLive()
            if obd.elm != nil, obd.carState != .connected { Task { await obd.retryCar() } }
        }
    }

    func endIncident() {
        leaveAlone(false)
        incidentID = nil
    }

    /// Throws away one opened by mistake.
    func discardIncident() {
        let id = incidentID
        endIncident()
        editLog { log in log.incidents.removeAll { $0.id == id } }
    }

    /// The voltage as it goes, and the codes once the car answers.
    private func followIncident() async {
        guard incident != nil else { return }
        if let sample = latest, let volts = sample.volts {
            let reading = StartIncident.Reading(date: sample.at, volts: volts, fromPort: sample.voltsFromPort, checked: sample.portCalibrated)
            editIncident { $0.note(reading) }
        } else if incident?.readings.isEmpty == true, let first = obd.firstPortVolts.first {
            let reading = portReading(first)
            editIncident { $0.note(reading) }
        }
        guard incident?.codes == nil, !leavingAlone, obd.carState == .connected, !readingCodes, Date().timeIntervalSince(incidentCodesAt) > 20 else { return }
        incidentCodesAt = Date()
        let elm = obd.elm
        await readCodes()
        guard let codes, codesError == nil, session === elm else { return }
        let silent = silentModules
        editIncident {
            $0.codes = codes
            $0.codesAt = Date()
            $0.silentModules = silent
        }
    }

    /// The app itself saw it charging in the last few hours.
    var seenCharging: Date? {
        guard let chargedAt, Date().timeIntervalSince(chargedAt) < TwelveVoltLimits.restedAfter else { return nil }
        return chargedAt
    }

    private var chargedAgo: Double? {
        [chargedAt, markedCharging ? Date() : nil].compactMap { $0 }.max().map { max(0, Date().timeIntervalSince($0)) }
    }

    private static let chargedKey = "twelveVoltChargedAt"

    private static func remember(_ date: Date?, _ key: String, _ car: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        all[car] = date
        // Not to come back from under the model's name once it's been changed here.
        if car != Preferences.shared.modelId { all[Preferences.shared.modelId] = nil }
        UserDefaults.standard.set(all, forKey: key)
    }

    /// This car's own, else one kept under its model while its VIN hadn't been read.
    private static func recall(_ key: String, _ car: String) -> Date? {
        let all = UserDefaults.standard.dictionary(forKey: key)
        return (all?[car] ?? all?[Preferences.shared.modelId]) as? Date
    }

    private func loadMarks() {
        // A mark made today survives the adapter reconnecting, but not a visit to the demo car.
        if sessionIsDemo || marksAreDemo || marksCar != car { chargingMark = nil }
        marksAreDemo = sessionIsDemo
        marksCar = car
        chargedSavedAt = nil
        if sessionIsDemo {
            chargedAt = obd.demoScenario.chargedAgo.map { Date().addingTimeInterval(-$0) }
            return
        }
        let saved = Self.recall(Self.chargedKey, car)
        // Charges recorded on the Charging screen count too.
        chargedAt = [saved, ChargeStore.shared.sessions.last?.updated].compactMap { $0 }.max()
    }

    /// Notes the 12 V battery being charged now, whatever is doing it.
    private func noteCharging(_ sample: TwelveVoltSample) {
        let filling = (sample.iccu?.ldcAmps ?? 0) >= TwelveVoltLimits.idleAmps && (sample.iccu?.batteryAmps ?? 0) > 0.5
        guard filling || sample.power == .charging || sample.power == .toppingUp else { return }
        chargedAt = sample.at
        guard !sessionIsDemo, sample.at.timeIntervalSince(chargedSavedAt ?? .distantPast) > 60 else { return }
        chargedSavedAt = sample.at
        Self.remember(sample.at, Self.chargedKey, car)
    }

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
    @ObservationIgnored private var sessionIsDemo = false
    @ObservationIgnored private var visits = VisitLog()
    @ObservationIgnored private var offSnapshot: UUID?
    @ObservationIgnored private var savedAt: Date?
    @ObservationIgnored private var probedAt: Date?

    /// About a quarter of an hour at one a second.
    static let sampleLimit = 900

    init(obd: OBDService) {
        self.obd = obd
    }

    var iccuUnsupported: Bool { obd.iccu == .unsupported }

    /// The car the readings belong to. A silent car can't say who it is: it's taken to be the last one.
    var car: String { Preferences.shared.vin ?? Preferences.shared.modelId }

    var history: [TwelveVoltSnapshot] {
        sessionIsDemo ? demoHistory : store.history(car: car)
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
        // Another connection may be another car: only an incident still open goes on with it.
        if session != nil { unclaimed.formIntersection(incidentID.map { [$0] } ?? []) }
        session = elm
        sessionIsDemo = obd.demo != nil
        samples = []
        latest = nil
        analysis = nil
        codes = nil
        silentModules = []
        codesError = nil
        portUnsupported = false
        portRefusals = 0
        // A dropped connection mid-drive doesn't mean the car went to sleep.
        if sessionIsDemo || lastSeenDemo { lastSeen = nil }
        lastSeenDemo = sessionIsDemo
        loadCalibration()
        loadMarks()
        visits = VisitLog()
        offSnapshot = nil
        savedAt = nil
        probedAt = nil
        demoLog = sessionIsDemo ? obd.demoScenario.log(now: Date(), car: car) : TwelveVoltLog()
        cancelStartTest()
        // Reconnected while the car is locked and waiting: it's still to be left alone.
        if leavingAlone { obd.pauseLive() }
        demoHistory = sessionIsDemo ? obd.demoScenario.history(now: Date(), car: car) : []
        rest = sessionIsDemo && obd.demoScenario.offFor != nil ? .hours : .notSure
    }

    /// One reading. Leaves the adapter alone while a run is being timed or the start-up test has it.
    private func tick() async {
        await read()
        await followIncident()
    }

    private func read() async {
        if session !== obd.elm { newSession(obd.elm) }
        // The car says who it is a moment after connecting, or later if it missed the question.
        if marksCar != car {
            loadMarks()
            if !sessionIsDemo { store.refile(visits.all, to: car) }
        }
        if !sessionIsDemo, let vin = obd.vin?.text {
            if !unclaimed.isEmpty {
                let ids = unclaimed
                unclaimed = []
                logs.edit { $0 = $0.refiling(ids, to: vin) }
            }
            store.reunite(vin: vin)
            logs.reunite(vin: vin, others: Set(store.snapshots.map(\.car)))
        }
        defer { expire() }
        guard let elm = obd.elm, obd.run == nil, startTest == nil || testLoop == nil else { return }
        let state = obd.carState
        guard state != .connecting, state != .disconnected else { return }
        if !leavingAlone, obd.iccu == .asleep, state == .connected, Date().timeIntervalSince(probedAt ?? .distantPast) > 20 {
            probedAt = Date()
            await obd.probeICCU()
        }
        var port: Double?
        if !portUnsupported {
            let answer = try? await elm.readVoltage()
            port = answer?.value
            guard session === elm else { return }
            // One "?" can be a garbled command: give up only when it's all the adapter ever says.
            if answer == .unsupported { portRefusals += 1 } else if port != nil { portRefusals = 0 }
            portUnsupported = portRefusals >= 3
        }
        guard !Task.isCancelled, session === elm, obd.elm === elm else { return }
        let values = obd.carState == .connected ? obd.fresh(TwelveVoltSample.sensorIDs) : [:]
        var power: CarPower?
        if values.isEmpty {
            // Answering, but nothing about 12 V: not enough to call it asleep.
            if case .noAnswer = obd.carState, obd.carSilent {
                power = CarPower.whenSilent(lastSeen: lastSeen?.power, secondsAgo: lastSeen.map { Date().timeIntervalSince($0.at) } ?? 0)
            } else {
                power = .unknown
            }
        }
        guard !values.isEmpty || port != nil else { return judge() }
        let seen = CarPower(values: values)
        if seen != .unknown { lastSeen = (Date(), seen) }
        if let port {
            calibration.observe(port)
            learn(port)
            obd.notePortVolts(port)
        }
        let corrected = port.flatMap(calibration.corrected)
        var sample = TwelveVoltSample(
            at: Date(), values: values, iccuAt: obd.readAt("ldcAmps"), portVolts: corrected ?? port,
            portCalibrated: corrected != nil && calibration.isProven, power: power
        )
        sample.portCorrected = corrected != nil
        add(sample)
    }

    // MARK: The adapter's own voltage

    private static let calibrationKey = "portCalibrations"

    private func loadCalibration() {
        calibration = sessionIsDemo ? obd.demoScenario.calibration : PortCalibration()
        adapterId = sessionIsDemo ? nil : obd.link.adapterId
        calibrationSavedAt = nil
        guard let adapterId, let saved = UserDefaults.standard.dictionary(forKey: Self.calibrationKey)?[adapterId] as? Data,
              let known = try? JSONDecoder().decode(PortCalibration.self, from: saved) else { return }
        calibration = known
    }

    /// How this start's lowest compares with the car's own earlier ones.
    var startComparison: StartUpComparison? {
        guard let lowest = startTest?.evidenceVolts else { return nil }
        return StartUpComparison.of(lowest, history: history.filter { !visits.all.contains($0.id) })
    }

    /// Compares one reading of the adapter's with the car's own, when the car's is a few seconds old at most.
    private func learn(_ port: Double) {
        let now = Date()
        let near = obd.fresh(["aux12Volts", "bms12Volts"], within: 3, now: now)
        guard obd.answering, let car = near["aux12Volts"] ?? near["bms12Volts"] else { return }
        let before = calibration.words
        let known = calibration.isKnown
        calibration.learn(raw: port, car: car, at: now)
        if !known, calibration.isKnown {
            // What's on the graph already gets the same correction, so learning it isn't drawn as a jump.
            for i in samples.indices where !samples[i].portCorrected {
                guard let raw = samples[i].portVolts, let v = calibration.corrected(raw) else { continue }
                samples[i].portVolts = v
                samples[i].portCorrected = true
            }
        }
        guard let adapterId, calibration.words != before || now.timeIntervalSince(calibrationSavedAt ?? .distantPast) > 60,
              let data = try? JSONEncoder().encode(calibration) else { return }
        calibrationSavedAt = now
        var all = UserDefaults.standard.dictionary(forKey: Self.calibrationKey) ?? [:]
        all[adapterId] = data
        UserDefaults.standard.set(all, forKey: Self.calibrationKey)
    }

    private func add(_ sample: TwelveVoltSample) {
        samples.append(sample)
        latest = sample
        noteCharging(sample)
        // Seen in use: whatever was said about how long it had been off no longer holds.
        if rest != .notSure, [.on, .ready, .charging].contains(sample.power) { rest = .notSure }
        if samples.count > Self.sampleLimit { samples.removeFirst(samples.count - Self.sampleLimit) }
        judge()
        save(sample)
    }

    private func expire() {
        if let last = latest, Date().timeIntervalSince(last.at) > TwelveVoltLimits.staleAfter { latest = nil }
    }

    private func judge() {
        guard session != nil else { return }
        let log = self.log
        let now = Date()
        let earlier = history.filter { !visits.all.contains($0.id) }
        analysis = TwelveVoltAnalysis(
            samples: samples, now: now, offFor: rest.seconds, first: firstReadings, chargedAgo: chargedAgo,
            failedStart: log.incidents.last?.date, codes: codes, silentModules: silentModules,
            history: log.current(earlier, now: now), carHistory: earlier, loadTests: log.currentLoadTests(now: now), battery: log.battery(at: now),
            startLowestVolts: startTest?.evidenceVolts, iccuUnsupported: iccuUnsupported
        )
    }

    /// Keeps this visit in the history, up to date with the latest reading and its time. Never the demo
    /// car's.
    private func save(_ sample: TwelveVoltSample, force: Bool = false) {
        guard !sessionIsDemo, session === obd.elm, let analysis, sample.volts != nil else { return }
        // Every reading is shown to the log, so it sees each change of state when it happens.
        guard let entry = visits.entry(power: sample.power, verdict: analysis.verdict, at: sample.at) else { return }
        let before = store.snapshots.first { $0.id == entry.id }
        guard force || before == nil || sample.at.timeIntervalSince(savedAt ?? .distantPast) >= 15 else { return }
        savedAt = sample.at
        if sample.power.isOff { offSnapshot = entry.id }
        let rested: Bool? = sample.power.isOff ? (analysis.restedVolts != nil ? true : rest == .notSure ? nil : false) : nil
        var snapshot = TwelveVoltSnapshot(
            date: sample.at, car: car, sample: sample, rested: rested, verdict: analysis.verdict,
            startLowestVolts: before?.startLowestVolts, odometerKm: obd.latest["odometer"] ?? before?.odometerKm
        )
        snapshot.id = entry.id
        snapshot.since = entry.since
        snapshot.restedVolts = sample.power == .asleep ? analysis.restedVolts : nil
        snapshot.recentlyCharged = chargedAgo.map { $0 < TwelveVoltLimits.restedAfter } ?? false
        store.upsert(snapshot)
    }

    /// Adds a start-up test's lowest voltage to the visit it was measured on, leaving its verdict alone.
    private func saveStartLowest() {
        guard !sessionIsDemo, let lowest = startTest?.evidenceVolts, let id = offSnapshot,
              var snapshot = store.snapshots.first(where: { $0.id == id }) else { return }
        snapshot.startLowestVolts = lowest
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
            let found = try await Diagnostics(elm: elm).scanCodes(Diagnostics.twelveVoltModules)
            guard session === elm, obd.elm === elm else { return }
            codes = found.flatMap(\.codes)
            silentModules = Diagnostics.missing(from: found, asked: Diagnostics.twelveVoltModules)
            keep(modules: found, emission: nil)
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
        guard let elm = obd.elm, session === elm, testLoop == nil else { return }
        if let sample = latest, sample.power.isOff { save(sample, force: true) }
        startTest = StartUpTest(calibrated: calibration.isProven)
        obd.pauseLive()
        ScreenAwake.hold("start-test")
        testLoop = Task { [weak self] in
            var askedAt = Date.distantPast
            // The adapter's own setup (a failed search undoes it), done now so it can't hold up the readings
            // when Start is pressed. Nothing is sent to the car.
            try? await elm.initialiseIfNeeded()
            while !Task.isCancelled {
                guard let self, self.obd.elm === elm, let test = self.startTest, !test.isOver else { break }
                if let volts = (try? await elm.readVoltage())?.value {
                    guard !Task.isCancelled else { break }
                    self.startTest?.add(at: Date(), volts: self.calibration.corrected(volts) ?? volts)
                } else {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                // Now and then while waiting, in case the drop was too quick to see.
                let phase = self.startTest?.phase
                let every: TimeInterval = phase == .starting ? 0.5 : 3
                // Charging began before the car said anything: it may still say when it was READY.
                let unsaid = self.startTest?.readyFromVoltage == true && self.startTest?.secondsToReady == nil
                if phase == .starting || phase == .waiting || unsaid, Date().timeIntervalSince(askedAt) > every {
                    askedAt = Date()
                    if await Self.isReady(elm), !Task.isCancelled { self.startTest?.ready(at: Date()) }
                }
            }
            guard let self, !Task.isCancelled else { return }
            // The adapter went, or another car took over: these readings belong to neither.
            guard self.session === elm, self.obd.elm === elm else { return self.cancelStartTest() }
            self.endStartTest()
        }
    }

    /// Reads just the two pages that say READY.
    private static func isReady(_ elm: ELM327) async -> Bool {
        guard (try? await elm.initialiseIfNeeded()) != nil else { return false }
        let sensors = EGMPSensors.all.filter { ["hvLive", "charger", "ignition"].contains($0.id) }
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
        saveStartLowest()
        // The car was off when the adapter connected: meet it now.
        if obd.carState != .connected { Task { await obd.retryCar() } }
    }

    /// Stops it from the screen, or closes its results. If the car had started, meets it.
    func closeStartTest() {
        let started: Bool
        switch startTest?.phase {
        case .starting?, .settling?: started = testLoop != nil
        default: started = false
        }
        cancelStartTest()
        if started, obd.carState != .connected { Task { await obd.retryCar() } }
    }

    private func cancelStartTest() {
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
