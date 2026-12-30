import Foundation

/// What the car is doing, as far as its 12 V system is concerned.
public enum CarPower: String, Codable, Sendable {
    /// READY to drive: the high-voltage relay closed and the ignition on, so the ICCU should charge.
    case ready
    /// Plugged in and charging: the relay closed with the ignition off. The ICCU looks after the 12 V too.
    case charging
    /// Off, with the high voltage on by itself: the car tops its 12 V battery up like this.
    case toppingUp
    /// Switched on without READY (accessories): the 12 V battery runs everything.
    case on
    /// Off, but its modules still answer (just used, or woken by unlocking).
    case awake
    /// Off and silent.
    case asleep
    /// It answers, but not enough to tell, or its modules disagree.
    case unknown

    public var isOff: Bool { self == .awake || self == .asleep }
    /// The ICCU has the main battery to charge from.
    public var highVoltageOn: Bool { [.ready, .charging, .toppingUp].contains(self) }

    public var words: String {
        switch self {
        case .ready: return "READY"
        case .charging: return "Plugged in, charging"
        case .toppingUp: return "Off, high voltage on"
        case .on: return "On, not READY"
        case .awake: return "Off, still awake"
        case .asleep: return "Off, asleep"
        case .unknown: return "Unknown"
        }
    }

    /// For a car that has stopped answering. One last seen running hasn't been seen to switch off, so for a
    /// while it may only be the connection.
    public static func whenSilent(lastSeen: CarPower?, secondsAgo: Double) -> CarPower {
        if let lastSeen, lastSeen.highVoltageOn, secondsAgo < 2 * 3600 { return .unknown }
        return .asleep
    }

    /// The sensors `init(values:)` reads.
    public static let sensorIDs = ["hvLive", "charger", "gear", "vcuSpeed", "speed", "rpmFront", "rpmRear", "ignition"]

    /// From one round of readings. Moving, or a drive gear, is READY whatever else is said. Standing in Park,
    /// READY takes the high voltage on, the ignition on and no charger. The ICCU running is no proof by
    /// itself: it also runs while plugged in, and by itself to top up the 12 V battery.
    public init(values: [String: Double]) {
        let speeds = [values["vcuSpeed"], values["speed"]].compactMap { $0 }
        let motors = [values["rpmFront"], values["rpmRear"]].compactMap { $0 }.filter { abs($0) < 25_000 }
        let moving = speeds.contains { abs($0) >= 1 } || motors.contains { abs($0) >= 50 }
        let inGear = values["gear"].map { [5, 7].contains(Int($0)) } ?? false
        if moving || inGear {
            self = .ready
            return
        }
        let ignition = values["ignition"].map { $0 >= 0.5 }
        guard let live = values["hvLive"].map({ $0 >= 0.5 }) else {
            self = .unknown
            return
        }
        guard live else {
            switch ignition {
            case true?: self = .on
            case false?: self = .awake
            case nil: self = .unknown
            }
            return
        }
        if values["charger"].map({ $0 >= 0.5 }) == true { self = .charging; return }
        switch ignition {
        case true?: self = .ready
        case false?: self = .toppingUp
        case nil: self = .unknown
        }
    }
}

/// Where the diagnosis draws its lines. Rules of thumb for a 12 V lead-acid battery and its charger, not
/// Kia's limits.
public enum TwelveVoltLimits {
    public static let chargingVolts = 13.5...15.1
    /// The converter counts as idle below this, A.
    public static let idleAmps = 1.0
    /// "Positive or near zero" battery current, A.
    public static let nearZeroAmps = -1.0
    /// These cars can rest the charger from about here.
    public static let toppedUpSoc = 90.0
    public static let toppedUpVolts = 12.5
    /// Below this with no charging, the battery is carrying the car.
    public static let carryingVolts = 12.8
    /// A fall across the window that counts as falling, V.
    public static let fallingVolts = 0.05
    /// How long "not charging" must hold, s.
    public static let notChargingFor = 60.0
    /// A rested battery below this is low on charge, V. Lower than the textbook figure for a half-full one,
    /// as opening the car to plug in the adapter already pulls it down: a good battery and a brand-new one
    /// both read 12.0–12.2 V in a real EV6 that was awake.
    public static let lowVolts = 12.2
    /// And below this, very low, V.
    public static let flatVolts = 11.8
    /// Whatever the battery's health, the car may not start from here down, V.
    public static let mayNotStartVolts = 11.5
    /// Load test advice stays up this long after a failed start, s.
    public static let failedStartWindow = 30 * 86400.0
    /// Resting voltage means something after this long off, and not charging, s.
    public static let restedAfter = 3 * 3600.0
    /// Properly rested low readings, on separate days, that make a battery suspect.
    public static let repeatedLows = 3
    /// No battery rests above this for long: something is charging it, so the car isn't off.
    public static let aboveResting = 13.2
    /// Readings this far apart are on separate days, s.
    public static let separateDays = 18 * 3600.0
    /// The first readings after connecting, before the car reacts to being opened.
    public static let firstReadings = 3
    public static let firstWindow = 20.0
    /// How far back history counts, s.
    public static let historyWindow = 60 * 86400.0
    /// The least that makes a trend rather than a sample.
    public static let minimumSamples = 3
    public static let minimumSeconds = 4.0
    /// Readings further apart than this don't belong to one trend, s.
    public static let maximumGap = 15.0
    /// A reading this recent says what's happening now, whatever else has changed, s.
    public static let nowWithin = 6.0
    /// Older than this isn't "now", s.
    public static let staleAfter = 20.0
}

/// Everything known about the 12 V side at one moment.
public struct TwelveVoltSample: Equatable, Sendable {
    public var at: Date
    public var power: CarPower
    public var iccu: ICCU.Reading?
    /// When the ICCU gave that reading; it can be a few seconds older than the sample.
    public var iccuAt: Date?
    /// The BMS's own reading.
    public var bmsVolts: Double?
    /// Measured by the adapter at the OBD port, corrected when the adapter's error is known.
    public var portVolts: Double?
    /// `portVolts` has been corrected against the car's own readings, and the adapter seen to follow them.
    /// Without that it's no basis for a verdict: adapters can be a volt out, or stuck.
    public var portCalibrated = false
    /// Corrected, but not yet proven.
    public var portCorrected = false

    public init(at: Date, power: CarPower, iccu: ICCU.Reading? = nil, iccuAt: Date? = nil, bmsVolts: Double? = nil, portVolts: Double? = nil, portCalibrated: Bool = false) {
        self.portCalibrated = portCalibrated
        self.at = at
        self.iccuAt = iccu == nil ? nil : iccuAt ?? at
        self.power = power
        self.iccu = iccu
        self.bmsVolts = bmsVolts
        self.portVolts = portVolts
    }

    /// The car's own reading where there is one, else the adapter's.
    public var volts: Double? { iccu?.batteryVolts ?? bmsVolts ?? portVolts }

    /// `volts` came from the adapter, not the car.
    public var voltsFromPort: Bool { iccu?.batteryVolts == nil && bmsVolts == nil && portVolts != nil }

    /// "12 V battery: 14.3 V" or "At the OBD port: 13.3 V", by where it came from.
    static func line(_ samples: [TwelveVoltSample]) -> String? {
        guard let last = samples.last(where: { $0.volts != nil }) else { return nil }
        let same = samples.filter { $0.voltsFromPort == last.voltsFromPort }
        guard let v = TwelveVoltAnalysis.median(same.suffix(15).compactMap(\.volts)) else { return nil }
        return last.voltsFromPort
            ? String(format: "At the OBD port: %.1f V (%@).", v, last.portCalibrated ? "corrected" : last.portCorrected ? "corrected, not yet proven" : "not checked against the car")
            : String(format: "12 V battery: %.1f V.", v)
    }

    /// `samples` cut wherever `value` is missing, or nothing came in for a while, so a graph never draws
    /// across a gap.
    public static func segments(_ samples: [TwelveVoltSample], _ value: (TwelveVoltSample) -> Double?) -> [[(at: Date, value: Double)]] {
        Gaps.split(samples.map { ($0.at, value($0)) })
    }

    /// From live readings by sensor id. `power` is left to the caller for a silent car.
    public init(at: Date, values: [String: Double], iccuAt: Date? = nil, portVolts: Double?, portCalibrated: Bool = false, power: CarPower? = nil) {
        var r = ICCU.Reading()
        r.ldcTempC = values["ldcTemp"]
        r.ldcVolts = values["ldcVolts"]
        r.ldcAmps = values["ldcAmps"]
        r.ldcInputVolts = values["ldcInputVolts"]
        r.batteryAmps = values["aux12Amps"]
        r.batterySocPercent = values["aux12Soc"]
        r.batteryVolts = values["aux12Volts"]
        r.batteryTempC = values["aux12Temp"]
        self.init(at: at, power: power ?? CarPower(values: values), iccu: r.isEmpty ? nil : r, iccuAt: iccuAt, bmsVolts: values["bms12Volts"] ?? values["vcu12Volts"], portVolts: portVolts, portCalibrated: portCalibrated)
    }

    /// The live sensors a sample needs.
    public static let sensorIDs = CarPower.sensorIDs
        + ICCU.sensors(ICCU.ldc).map(\.id) + ["bms12Volts", "vcu12Volts"]
}

/// The range of a graph's axis: never so narrow that the last digit of a reading looks like a dip.
public enum AxisRange {
    /// The least a voltage graph spans, V.
    public static let volts = 0.5

    /// Around `values`, a little beyond each end, and at least `span` wide.
    public static func around(_ values: [Double], atLeast span: Double = volts) -> ClosedRange<Double> {
        guard let low = values.min(), let high = values.max() else { return 0...span }
        let width = max((high - low) * 1.1, span)
        let middle = (low + high) / 2
        return (middle - width / 2)...(middle + width / 2)
    }
}

/// Cutting readings at their gaps.
public enum Gaps {
    public static func split(_ points: [(Date, Double?)], longest: Double = TwelveVoltLimits.maximumGap) -> [[(at: Date, value: Double)]] {
        var out: [[(at: Date, value: Double)]] = []
        var current: [(at: Date, value: Double)] = []
        for (at, value) in points {
            if let last = current.last, value == nil || at.timeIntervalSince(last.at) > longest {
                out.append(current)
                current = []
            }
            if let value { current.append((at, value)) }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

/// One visit to the car, kept for the trend.
public struct TwelveVoltSnapshot: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    /// When these readings were taken.
    public var date: Date
    /// When the car went into this state; nil in snapshots from before this was kept.
    public var since: Date?
    /// The car's VIN, or its model when it gave none.
    public var car: String
    /// The car didn't give its VIN at the time, so whose this is was worked out later.
    public var vinUnread: Bool?
    public var power: CarPower
    /// Off, and not charging, long enough for the voltage to mean something; nil when that isn't known.
    public var rested: Bool?
    /// The 12 V battery had been charged in the few hours before.
    public var recentlyCharged: Bool?
    public var portVolts: Double?
    /// Nil in snapshots from before the app checked adapters.
    public var portCalibrated: Bool?
    public var batteryVolts: Double?
    public var batteryAmps: Double?
    public var socPercent: Double?
    public var temperatureC: Double?
    public var ldcVolts: Double?
    public var ldcAmps: Double?
    public var verdict: TwelveVoltAnalysis.Verdict
    /// The lowest voltage of a start-up test on this visit.
    public var startLowestVolts: Double?
    public var odometerKm: Double?
    /// The first reading after connecting, when the owner confirmed the car had been left for hours. The
    /// only kind of reading that counts towards judging the battery.
    public var restedVolts: Double?

    public init(date: Date, car: String, sample: TwelveVoltSample, rested: Bool?, verdict: TwelveVoltAnalysis.Verdict, startLowestVolts: Double? = nil, odometerKm: Double? = nil) {
        self.date = date
        self.car = car
        power = sample.power
        self.rested = rested
        portVolts = sample.portVolts
        portCalibrated = sample.portVolts == nil ? nil : sample.portCalibrated
        batteryVolts = sample.iccu?.batteryVolts ?? sample.bmsVolts
        batteryAmps = sample.iccu?.batteryAmps
        socPercent = sample.iccu?.batterySocPercent
        temperatureC = sample.iccu?.batteryTempC
        ldcVolts = sample.iccu?.ldcVolts
        ldcAmps = sample.iccu?.ldcAmps
        self.verdict = verdict
        self.startLowestVolts = startLowestVolts
        self.odometerKm = odometerKm
    }

    public var volts: Double? { batteryVolts ?? portVolts }

    /// Kept for each car.
    public static let limitPerCar = 120

    /// Entries saved while the VIN hadn't been read are filed under the car's model, where its history
    /// can't see them. Gives them back to `vin`, unless more than one car of that make is known and they
    /// could be either's. Nil when there's nothing to move.
    public static func reuniting(_ list: [TwelveVoltSnapshot], vin: String) -> [TwelveVoltSnapshot]? {
        guard let make = VIN(vin)?.make else { return nil }
        let known = Set(list.map(\.car).filter { VIN($0)?.make == make }).union([vin])
        guard known.count == 1 else { return nil }
        let models = Set(Vehicles.all.filter { $0.platform == .egmp && $0.make == make }.map(\.id))
        func isStray(_ s: TwelveVoltSnapshot) -> Bool {
            // Filed as "any other car", but with figures only an E-GMP car's ICCU gives.
            models.contains(s.car) || (s.car == Vehicles.generic.id && (s.ldcVolts != nil || s.socPercent != nil))
        }
        guard list.contains(where: isStray) else { return nil }
        return list.map { s in
            guard isStray(s) else { return s }
            var s = s
            s.car = vin
            s.vinUnread = true
            return s
        }
    }

    /// `list` with these entries given to another car: the one it turned out to be.
    public static func refiling(_ list: [TwelveVoltSnapshot], _ ids: Set<UUID>, to car: String) -> [TwelveVoltSnapshot] {
        list.map { s in
            guard ids.contains(s.id) else { return s }
            var s = s
            s.car = car
            return s
        }
    }

    /// `list` with `snapshot` replacing the one with its id, or added, in date order; the car's oldest go
    /// past `limitPerCar`.
    public static func adding(_ snapshot: TwelveVoltSnapshot, to list: [TwelveVoltSnapshot]) -> [TwelveVoltSnapshot] {
        var out = list.filter { $0.id != snapshot.id }
        out.append(snapshot)
        out.sort { $0.date < $1.date }
        var extra = out.filter { $0.car == snapshot.car }.count - limitPerCar
        out.removeAll { s in
            guard extra > 0, s.car == snapshot.car else { return false }
            extra -= 1
            return true
        }
        return out
    }

    /// A low voltage after a proper, confirmed rest.
    public var isLowAtRest: Bool {
        guard power == .asleep, let restedVolts else { return false }
        return restedVolts < TwelveVoltLimits.lowVolts
    }

    /// The verdict to show. Entries from before the app stopped judging a car that was awake, or that
    /// nobody had confirmed was rested, aren't shown as if they meant something.
    public var shownVerdict: TwelveVoltAnalysis.Verdict {
        guard power.isOff, restedVolts == nil, [.low, .flat, .suspect, .lowNotRested, .restingNormal].contains(verdict) else { return verdict }
        return power == .awake ? .awake : .notRested
    }
}

extension TwelveVoltSnapshot {
    /// The owner has taken back that the car was rested: this reading no longer counts for anything.
    public var withoutRest: TwelveVoltSnapshot {
        guard restedVolts != nil else { return self }
        var s = self
        s.restedVolts = nil
        s.rested = false
        s.verdict = .notRested
        return s
    }
}

/// Which history entry a reading belongs to. Each stretch in one state is its own entry, and so is each
/// verdict within it, so what was true while driving is never overwritten by what came after.
public struct VisitLog: Sendable {
    private var state: CarPower?
    private var since: Date?
    private var ids: [String: UUID] = [:]
    /// Every entry made on this connection.
    public private(set) var all: Set<UUID> = []

    /// A state must hold this long to be an entry, s: a flicker isn't a visit.
    public static let settles = 10.0
    private static let unjudged = "unjudged"

    public init() {}

    /// Nil when this reading isn't worth keeping: the state is unknown or has only just changed, or a
    /// stretch already judged can't be judged just now.
    public mutating func entry(power: CarPower, verdict: TwelveVoltAnalysis.Verdict, at: Date) -> (id: UUID, since: Date)? {
        // Not knowing for a moment doesn't mean anything changed.
        guard power != .unknown else { return nil }
        if power != state {
            state = power
            since = at
            ids = [:]
        }
        guard let since, at.timeIntervalSince(since) >= Self.settles else { return nil }
        let judged = ![.cantTell, .awake, .notRested].contains(verdict)
        if !judged, ids.keys.contains(where: { $0 != Self.unjudged }) { return nil }
        let key = judged ? verdict.rawValue : Self.unjudged
        // A stretch that couldn't be judged at first is the same one once it can.
        let id = ids[key] ?? (judged ? ids.removeValue(forKey: Self.unjudged) : nil) ?? UUID()
        ids[key] = id
        all.insert(id)
        return (id, since)
    }
}

/// Is the car charging its 12 V battery, and how does the battery look? Worked out from a trend of
/// readings, never one, with the numbers behind it and what couldn't be checked.
public struct TwelveVoltAnalysis: Equatable, Sendable {
    public enum Verdict: String, Codable, Sendable, CaseIterable {
        case chargingNormally, toppedUp, notCharging, low, flat, suspect
        /// Off, and the voltage is where it should be. Says nothing about how it copes with a load.
        case restingNormal
        /// No longer reached; kept so old history loads.
        case lowNotRested
        /// Soon after charging, which flatters any battery.
        case recentlyCharging
        /// Off but awake: its computers pull the voltage down, so it says nothing about the battery.
        case awake
        /// Silent, but nobody has said it's been left for hours.
        case notRested
        case cantTell
    }

    public var verdict: Verdict
    public var title: String
    /// In plain English, one or two sentences.
    public var summary: String
    public var reasons: [String]
    public var nextSteps: [String]
    public var notChecked: [String]
    /// The voltage judged as properly rested, when there was one.
    public private(set) var restedVolts: Double?

    /// Needs dealing with before relying on the car.
    public var isUrgent: Bool { verdict == .notCharging || verdict == .flat }

    /// Shown with every verdict.
    public static let loadTestNote = "OBD can't load test a battery. Only a proper load test shows whether it still holds its charge under load."

    static let dontRely = "Don't rely on the car for a journey: if the 12 V battery runs down while driving, the car can lose drive power."

    static let causes = "Possible causes: the battery itself, something draining it while parked, or it not being charged enough."

    /// `offFor` is how long the owner says the car has been parked, nil when they haven't. `first` is the
    /// first readings after connecting, the start of `samples` unless given. `chargedAgo` is how long since
    /// its 12 V battery was last known to be charging, by driving, a charger or a top-up. `failedStart` is
    /// when it last failed to start. `history` is this battery's earlier snapshots, oldest first, and
    /// `carHistory` this car's, whatever the battery. `loadTests` are this battery's.
    public init(samples: [TwelveVoltSample], now: Date, offFor: Double? = nil, first: [TwelveVoltSample]? = nil, chargedAgo: Double? = nil, failedStart: Date? = nil, codes: [TroubleCode]? = nil, silentModules: [String] = [], history: [TwelveVoltSnapshot] = [], carHistory: [TwelveVoltSnapshot]? = nil, loadTests: [LoadTest] = [], battery: FittedBattery? = nil, startLowestVolts: Double? = nil, iccuUnsupported: Bool = false) {
        typealias L = TwelveVoltLimits
        verdict = .cantTell
        title = "Can't tell yet"
        summary = ""
        reasons = []
        nextSteps = []
        notChecked = []

        let trend = Self.trend(samples)
        let state = trend.last?.power
        let fresh = trend.last.map { now.timeIntervalSince($0.at) <= L.staleAfter } ?? false

        if trend.isEmpty {
            summary = "No 12 V readings yet."
            notChecked.append("Connect the adapter to measure the 12 V battery.")
        } else if !fresh {
            summary = "The last reading is too old to judge by."
            notChecked.append("No fresh readings from the car or the adapter.")
        } else if Self.isCharging(Self.iccuTrend(samples), now: now) {
            // What the ICCU is doing now is plain, whatever state the car is in.
            judgeCharging(samples, state: state ?? .unknown, now: now, iccuUnsupported: iccuUnsupported)
            if state != .ready, state != .charging {
                notChecked.append(state == .toppingUp
                    ? "READY: the car is off and topping up its 12 V battery by itself."
                    : "READY: the app can't tell. The ICCU also charges the 12 V battery while plugged in, or to top it up.")
            }
        } else if let state, state.highVoltageOn {
            judgeCharging(trend, state: state, now: now, iccuUnsupported: iccuUnsupported)
        } else if let state, state.isOff {
            if state == .awake {
                judgeAwake(trend)
            } else {
                judgeResting(trend, first: first ?? Self.first(samples), offFor: offFor, chargedAgo: chargedAgo, history: history)
            }
        } else {
            if let line = TwelveVoltSample.line(trend) { reasons.append(line) }
            if state == .on {
                summary = "The car is on but not READY, so the ICCU isn't expected to charge yet."
                nextSteps.append("Press the brake and Start until READY shows, then look again.")
            } else {
                summary = "The app can't tell whether the car is READY, so it can't say whether it should be charging."
                notChecked.append("READY: the car's modules didn't say, or didn't agree.")
            }
        }

        judgeEvidence(history, loadTests: loadTests, battery: battery, now: now)
        if let startLowestVolts {
            reasons.append(String(format: "Lowest while starting: %.1f V. ", startLowestVolts) + StartUpComparison.of(startLowestVolts, history: carHistory ?? history).words)
        }
        judgeCodes(codes, silent: silentModules)
        judgeFailedStart(failedStart, battery: battery, loadTests: loadTests, now: now)
        if [.suspect, .low, .flat].contains(verdict), loadTests.last?.verdict.failed != true {
            addStep(Self.getLoadTest)
        }
    }

    static let getLoadTest = "Have the 12 V battery load tested by a dealer, garage or battery shop, and add the result here."

    private mutating func addStep(_ step: String) {
        if !nextSteps.contains(step) { nextSteps.append(step) }
    }

    private static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated))
    }

    private mutating func judgeFailedStart(_ failed: Date?, battery: FittedBattery?, loadTests: [LoadTest], now: Date) {
        guard let failed, (0...TwelveVoltLimits.failedStartWindow).contains(now.timeIntervalSince(failed)) else { return }
        // Another battery's failure says nothing about this one, but the cause may still be in the car.
        if let battery, battery.date > failed {
            reasons.append("It failed to start on \(Self.day(failed)), before this battery was fitted. If the old battery wasn't the cause, it can happen again.")
            return
        }
        reasons.append("It failed to start on \(Self.day(failed)).")
        if let test = loadTests.last(where: { $0.date > failed }) {
            if test.verdict.passed {
                addStep("The battery passed a load test after the failed start, so ask a dealer to look for a drain or a charging fault too.")
            }
        } else {
            addStep(Self.getLoadTest)
        }
    }

    /// The first few readings after connecting; empty when they don't belong together.
    public static func first(_ samples: [TwelveVoltSample]) -> [TwelveVoltSample] {
        typealias L = TwelveVoltLimits
        let out = Array(samples.lazy.filter { $0.volts != nil }.prefix(L.firstReadings))
        guard out.count == L.firstReadings, let a = out.first, let b = out.last, b.at.timeIntervalSince(a.at) <= L.firstWindow else { return [] }
        return out
    }

    /// The newest readings that belong together: the same state, no long gap.
    static func trend(_ samples: [TwelveVoltSample]) -> [TwelveVoltSample] {
        guard let last = samples.last else { return [] }
        var out = [last]
        for s in samples.dropLast().reversed() {
            guard s.power == last.power, out[0].at.timeIntervalSince(s.at) <= TwelveVoltLimits.maximumGap else { break }
            out.insert(s, at: 0)
        }
        return out
    }

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    private static func enough(_ samples: [TwelveVoltSample]) -> Bool {
        guard let a = samples.first, let b = samples.last else { return false }
        return samples.count >= TwelveVoltLimits.minimumSamples && b.at.timeIntervalSince(a.at) >= TwelveVoltLimits.minimumSeconds
    }

    // MARK: READY or plugged in

    /// The ICCU's own readings in time order, each once however many samples repeat it, back to the last gap.
    static func iccuTrend(_ trend: [TwelveVoltSample]) -> [TwelveVoltSample] {
        var out: [TwelveVoltSample] = []
        for var s in trend {
            guard let r = s.iccu, r.ldcVolts != nil, r.ldcAmps != nil, r.batteryAmps != nil, let at = s.iccuAt else { continue }
            if let last = out.last {
                if at <= last.at { continue }
                if at.timeIntervalSince(last.at) > TwelveVoltLimits.maximumGap { out = [] }
            }
            s.at = at
            out.append(s)
        }
        return out
    }

    /// Whether the last few of the ICCU's readings clearly show it charging the battery.
    static func isCharging(_ samples: [TwelveVoltSample], now: Date) -> Bool {
        typealias L = TwelveVoltLimits
        guard let last = samples.last, now.timeIntervalSince(last.at) <= L.nowWithin, enough(samples) else { return false }
        let recent = samples.filter { last.at.timeIntervalSince($0.at) <= 15 }
        guard let output = median(recent.compactMap { $0.iccu?.ldcVolts }), let amps = median(recent.compactMap { $0.iccu?.batteryAmps }),
              let ldc = median(recent.compactMap { $0.iccu?.ldcAmps }) else { return false }
        return L.chargingVolts.contains(output) && amps >= L.nearZeroAmps && ldc >= L.idleAmps
    }

    private mutating func judgeCharging(_ trend: [TwelveVoltSample], state: CarPower, now: Date, iccuUnsupported: Bool) {
        typealias L = TwelveVoltLimits
        let samples = Self.iccuTrend(trend)
        // The BMS can go on answering after the ICCU falls silent: old readings say nothing about now.
        guard let last = samples.last, now.timeIntervalSince(last.at) <= L.staleAfter else {
            if state == .charging {
                title = "12 V top-up not confirmed"
                summary = "The car is plugged in and charging, but the ICCU isn't giving its 12 V readings, so the app can't see whether it's topping up the 12 V battery too. This isn't a fault."
            } else {
                summary = "The car is \(state == .ready ? "READY" : "off with its high voltage on"), but the ICCU's 12 V readings aren't available."
            }
            notChecked.append(iccuUnsupported
                ? "ICCU 12 V data: not available on this car."
                : "ICCU 12 V data: the module isn't answering. It may be asleep.")
            if let line = TwelveVoltSample.line(trend) { reasons.append(line) }
            return
        }
        guard Self.enough(samples) else {
            summary = "Still gathering readings: one sample isn't enough to judge by."
            notChecked.append("A trend: a few more seconds of readings are needed.")
            return
        }
        // The latest stretch decides, by its middle value, so one odd reading changes nothing.
        let recent = samples.filter { last.at.timeIntervalSince($0.at) <= 15 }
        func mid(_ path: KeyPath<ICCU.Reading, Double?>) -> Double? { Self.median(recent.compactMap { $0.iccu?[keyPath: path] }) }
        let output = mid(\.ldcVolts) ?? 0, ldcAmps = mid(\.ldcAmps) ?? 0, amps = mid(\.batteryAmps) ?? 0
        let soc = mid(\.batterySocPercent)
        let volts = Self.median(recent.compactMap { $0.iccu?.batteryVolts ?? $0.bmsVolts })

        reasons.append(String(format: "ICCU output: %.1f V, %.1f A.", output, ldcAmps))
        reasons.append(String(format: "12 V battery current: %+.1f A (%@).", amps, amps > 0.5 ? "charging" : amps < -0.5 ? "draining" : "about zero"))
        if let volts { reasons.append(String(format: "12 V battery: %.1f V", volts) + (soc.map { String(format: ", %.0f%% charged.", $0) } ?? ".")) }
        if soc == nil { notChecked.append("The 12 V battery's state of charge.") }

        if L.chargingVolts.contains(output), amps >= L.nearZeroAmps {
            verdict = .chargingNormally
            title = "Charging normally"
            summary = "The car is charging its 12 V battery right now. That shows the charger works, not that the battery is good: a worn battery can look fine while it's being charged."
            nextSteps.append("To judge the battery itself, connect again after the car has been locked and left for at least 3 hours, or have it load tested.")
            return
        }
        if let soc, let volts, soc >= L.toppedUpSoc, volts >= L.toppedUpVolts {
            verdict = .toppedUp
            title = "Battery topped up, charging paused"
            summary = "The 12 V battery is nearly full, so the car is resting the charger. This isn't a fault: charging starts again as the battery is used."
            return
        }
        let draining = Self.draining(samples)
        if let since = draining, state == .ready {
            let held = last.at.timeIntervalSince(since)
            if held >= L.notChargingFor {
                verdict = .notCharging
                title = "Not charging: check now"
                summary = "The car is READY but its 12 V battery is running down instead of charging."
                reasons.append(String(format: "Held for %.0f seconds.", held))
                nextSteps = [Self.dontRely, "Contact your breakdown service or a dealer, and show them this report."]
            } else {
                title = "Not charging so far"
                summary = String(format: "The 12 V battery is draining. Brief pauses are normal, so the app watches for a minute before calling it a fault: %.0f seconds to go.", L.notChargingFor - held)
                notChecked.append("Whether it lasts: keep the car READY and this screen open.")
            }
            return
        }
        summary = state == .charging
            ? "The car is plugged in, but isn't clearly topping up its 12 V battery at the moment. It may do so in turns. This isn't a fault by itself."
            : state == .toppingUp
            ? "The car is off with its high voltage on, but the 12 V readings don't show clear charging."
            : "The readings don't clearly show charging or a fault."
        if !L.chargingVolts.contains(output) {
            reasons.append(String(format: "ICCU output isn't in the usual charging range of %.1f–%.1f V.", L.chargingVolts.lowerBound, L.chargingVolts.upperBound))
        } else {
            reasons.append("The ICCU is running, but the car is drawing more than it puts out.")
        }
        nextSteps.append(state == .charging ? "Keep this screen open for a while as it charges." : "Keep the car READY and this screen open for a minute or two.")
    }

    /// Since when the battery has been carrying the car with the converter idle; nil when it isn't now.
    /// A stray reading or two doesn't restart the count.
    static func draining(_ samples: [TwelveVoltSample]) -> Date? {
        typealias L = TwelveVoltLimits
        func idle(_ s: TwelveVoltSample) -> Bool {
            guard let r = s.iccu, let ldc = r.ldcAmps, let amps = r.batteryAmps else { return false }
            // The % goes missing after a battery change. Below the voltage at which the car may rest its
            // charger, it isn't needed: the battery can't be topped up.
            let short = r.batterySocPercent.map { $0 < L.toppedUpSoc } ?? ((r.batteryVolts ?? s.bmsVolts).map { $0 < L.toppedUpVolts } ?? false)
            return ldc < L.idleAmps && amps < -0.5 && short
        }
        var run: [TwelveVoltSample] = []
        var odd = 0
        for s in samples.reversed() {
            if idle(s) { odd = 0 } else {
                odd += 1
                if odd > 2 { break }
                continue
            }
            run.insert(s, at: 0)
        }
        guard run.count >= L.minimumSamples, let first = run.first else { return nil }
        let volts = run.compactMap { $0.iccu?.batteryVolts ?? $0.bmsVolts }
        guard volts.count >= L.minimumSamples else { return nil }
        let third = max(1, volts.count / 3)
        let start = median(Array(volts.prefix(third)))!, end = median(Array(volts.suffix(third)))!
        guard end < L.carryingVolts || start - end >= L.fallingVolts else { return nil }
        return first.at
    }

    // MARK: Off

    private mutating func judgeAwake(_ trend: [TwelveVoltSample]) {
        typealias L = TwelveVoltLimits
        verdict = .awake
        title = "Car awake: can't judge the battery"
        summary = "The car is off, but its computers are still running and pull the voltage down. A good battery and a weak one can read the same like this."
        let samples = trend.filter { $0.volts != nil }
        if let line = TwelveVoltSample.line(samples) { reasons.append(line) }
        notChecked.append("A rested voltage: lock the car, leave it at least 3 hours without charging, then connect and use the first reading.")
        notChecked.append("Charging: only visible with the car READY.")
        warnIfVeryLow(samples)
    }

    /// Not about the battery's health: whatever the reason, the car may not start.
    private mutating func warnIfVeryLow(_ samples: [TwelveVoltSample]) {
        guard samples.last?.voltsFromPort != true || samples.last?.portCalibrated == true, Self.enough(samples),
              let volts = Self.median(samples.suffix(10).compactMap(\.volts)), volts < TwelveVoltLimits.mayNotStartVolts else { return }
        nextSteps.append(String(format: "At %.1f V the car may not start, whatever the reason. Have a jump pack ready, and open It won't start if it doesn't.", volts))
    }

    private mutating func judgeResting(_ trend: [TwelveVoltSample], first: [TwelveVoltSample], offFor: Double?, chargedAgo: Double?, history: [TwelveVoltSnapshot]) {
        typealias L = TwelveVoltLimits
        let samples = trend.filter { $0.volts != nil }
        guard !samples.isEmpty else {
            summary = "The car is off and there's no voltage reading."
            notChecked.append("Voltage at the OBD port: this adapter can't measure it.")
            return
        }
        guard Self.enough(samples), let now = Self.median(samples.suffix(10).compactMap(\.volts)) else {
            summary = "Still gathering readings: one sample isn't enough to judge by."
            notChecked.append("A trend: a few more seconds of readings are needed.")
            return
        }
        // An adapter's own reading can be a volt out: only one checked against the car says anything.
        guard samples.last?.voltsFromPort != true || samples.last?.portCalibrated == true else {
            title = "Voltage not checked yet"
            summary = "The adapter's own voltage reading hasn't been checked against the car's, and some are a volt out, so the app won't judge the battery by it."
            if let line = TwelveVoltSample.line(samples) { reasons.append(line) }
            notChecked.append("The resting voltage. Open this screen once with the car READY and the app learns how far out this adapter is.")
            return
        }
        guard now <= L.aboveResting else {
            summary = "The voltage is too high for a car that's off: something is charging the 12 V battery."
            if let line = TwelveVoltSample.line(samples) { reasons.append(line) }
            notChecked.append("Whether the car is on: its modules aren't answering. Tap Retry with the car READY.")
            return
        }
        notChecked.append("Charging: only visible with the car READY.")
        if chargedAgo.map({ $0 < L.restedAfter }) ?? false {
            verdict = .recentlyCharging
            title = "Recently charging: can't judge the battery"
            summary = "Charging or driving in the last few hours moves the 12 V voltage, so this reading doesn't show how the battery is."
            if let line = TwelveVoltSample.line(samples) { reasons.append(line) }
            nextSteps.append("Read it again at least 3 hours after charging or driving, with the car locked.")
            warnIfVeryLow(samples)
            return
        }
        let resting = first.count >= L.firstReadings && first.allSatisfy({ $0.power == .asleep && (!$0.voltsFromPort || $0.portCalibrated) })
            ? Self.median(first.compactMap(\.volts)) : nil
        guard (offFor ?? 0) >= L.restedAfter, let volts = resting else {
            verdict = .notRested
            title = "Not rested: can't judge the battery"
            summary = "The car isn't answering, but that doesn't prove the battery has rested: unlocking or opening the car puts a load on it."
            if let line = TwelveVoltSample.line(samples) { reasons.append(line) }
            if (offFor ?? 0) < L.restedAfter {
                notChecked.append("A rested voltage: only you can say whether it's been parked for over 3 hours without charging. Say so below if it has.")
            } else {
                notChecked.append("A rested voltage: the car was awake, or the adapter unchecked, when the app connected. It has to be the first reading after connecting.")
            }
            warnIfVeryLow(samples)
            return
        }
        restedVolts = volts
        reasons.append(String(format: "%.1f V on connecting%@, after what you said was over 3 hours parked without charging.", volts, first.last?.voltsFromPort == true ? " (at the OBD port, corrected for this adapter)" : ""))
        let past = history.compactMap(\.restedVolts)
        if past.count >= 3, let usual = Self.median(past) {
            reasons.append(String(format: "This battery's usual rested reading: %.1f V.", usual))
        } else {
            notChecked.append("What's usual for this battery: \(past.count) of 3 earlier rested readings.")
        }
        if volts < L.lowVolts {
            let very = volts < L.flatVolts
            verdict = very ? .flat : .low
            title = very ? "Very low charge" : "Low charge"
            summary = "The 12 V battery is \(very ? "very " : "")low on charge after resting. " + Self.causes
            if very {
                nextSteps = [
                    "The car may not start. Charge or jump the 12 V battery as the owner's manual describes, or call your breakdown service.",
                    "If it starts, check here that it's charging before you rely on it.",
                ]
            } else {
                nextSteps.append("Switch the car to READY and check here that it's charging.")
            }
        } else {
            verdict = .restingNormal
            title = "Rested voltage in the normal range"
            summary = "The 12 V battery had a normal amount of charge after resting. That doesn't show how well it copes with a load."
            nextSteps.append("Switch the car to READY to check that it charges.")
        }
    }

    // MARK: Evidence from other days

    /// A battery is only called suspect on repeated, properly rested low readings, or a failed load test.
    private mutating func judgeEvidence(_ history: [TwelveVoltSnapshot], loadTests: [LoadTest], battery: FittedBattery?, now: Date) {
        typealias L = TwelveVoltLimits
        let recent = history.filter { now.timeIntervalSince($0.date) <= L.historyWindow }
        var lows: [(date: Date, volts: Double)] = []
        for s in recent where s.isLowAtRest && s.date.timeIntervalSince(lows.last?.date ?? .distantPast) >= L.separateDays {
            lows.append((s.date, s.restedVolts ?? 0))
        }
        if let restedVolts, restedVolts < L.lowVolts, now.timeIntervalSince(lows.last?.date ?? .distantPast) >= L.separateDays { lows.append((now, restedVolts)) }
        let chargesNormally = verdict == .chargingNormally || verdict == .toppedUp
            || recent.contains { $0.verdict == .chargingNormally || $0.verdict == .toppedUp }
        let test = loadTests.last
        if let test {
            reasons.append("Load test on \(Self.day(test.date)): \(test.verdict.words.lowercased()). \(test.figures).")
        } else {
            notChecked.append("A load test of this battery: none recorded.")
        }
        // Tested good after the first of them: the lows are about charge, not a worn-out battery.
        let cleared = test.map { t in t.verdict.passed && (lows.first.map { t.date >= $0.date } ?? true) } ?? false
        let repeated = lows.count >= L.repeatedLows && !cleared
        if !lows.isEmpty {
            reasons.append(String(format: "Low after a proper rest on %d separate day%@ (down to %.1f V).", lows.count, lows.count == 1 ? "" : "s", lows.map(\.volts).min() ?? 0))
            if lows.count < L.repeatedLows, test?.verdict.failed != true {
                notChecked.append("Whether it keeps happening: \(lows.count) of \(L.repeatedLows) rested low readings on separate days.")
            }
            if cleared { addStep("The battery passed a load test, so ask a dealer to look for a drain or a charging fault.") }
        }
        guard repeated || test?.verdict.failed == true else { return }
        if repeated, test?.verdict.failed != true, !chargesNormally {
            notChecked.append("Whether the car charges the battery normally: until that's seen, the charger could be the cause.")
            return
        }
        if test?.verdict.failed == true { addStep("The battery failed its load test: have it replaced, and check that the car charges the new one.") }
        // What's happening now matters more, or says nothing about the battery: leave it as it is.
        guard ![.notCharging, .flat, .cantTell, .awake, .notRested, .recentlyCharging].contains(verdict) else { return }
        if verdict == .chargingNormally { reasons.append("The car is charging it normally now.") }
        verdict = .suspect
        title = "Suspect battery"
        summary = test?.verdict.failed == true
            ? "It failed a load test."
            : "It keeps reading low after a proper rest, though the car charges it normally. Something draining it while parked would look the same: a load test tells them apart."
    }

    private mutating func judgeCodes(_ codes: [TroubleCode]?, silent: [String]) {
        guard let codes else {
            notChecked.append("Trouble codes: not read yet.")
            return
        }
        if !silent.isEmpty { notChecked.append("Trouble codes in \(silent.joined(separator: ", ")): no answer.") }
        for code in codes where code.concernsTwelveVolt {
            reasons.append("Trouble code \(code.displayCode): \(code.meaning ?? "meaning unknown") (\(code.stateText)).")
        }
        if codes.contains(where: \.isICCURecallCode) {
            nextSteps.append("P1A90-96 is a code Kia's ICCU recall bulletin checks for. Ask a dealer to check the ICCU and whether the recall applies to your car.")
        }
    }
}

/// The guided start-up test: the voltage at the OBD port from resting, through the press of Start, to a
/// minute after READY. It records whatever happens, however low the battery: a start that isn't caught
/// can't be asked for again on a weak one.
public struct StartUpTest: Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public var seconds: Double
        public var volts: Double
    }

    public enum Phase: Equatable, Sendable {
        /// Measuring the resting voltage.
        case resting
        /// Press Start.
        case waiting
        case starting
        /// READY: watching for a minute.
        case settling(since: Date)
        case finished
        /// Nothing happened for a long while.
        case noStart
    }

    public private(set) var phase: Phase = .resting
    public private(set) var points: [Point] = []
    public private(set) var restingVolts: Double?
    public private(set) var lowestVolts: Double?
    /// From the start of the dip to READY; nil when either wasn't seen.
    public private(set) var secondsToReady: Double?
    /// The car didn't say READY, so its moment is taken from the voltage jumping as charging began.
    public private(set) var readyFromVoltage = false
    public private(set) var settledVolts: Double?
    private var began: Date?
    private var dropAt: Date?

    /// Resting readings before asking for a start.
    public static let restingSeconds = 5.0
    /// A drop this far below resting means something has switched on, V. Adapters read in steps of 0.1.
    public static let dropVolts = 0.2
    /// A rise this far above resting means the 12 V battery is being charged, V.
    public static let riseVolts = 0.8
    public static let settleSeconds = 60.0
    /// Give up on READY this long after the last drop.
    public static let giveUpAfter = 120.0
    /// Or on Start being pressed.
    public static let waitFor = 300.0
    /// A start takes a few seconds; an earlier dip was a door or a light.
    static let startWindow = 20.0

    public var isOver: Bool { phase == .finished || phase == .noStart }

    /// The adapter's readings have been checked against the car's: without that, a low one is no reason to
    /// warn, nor evidence of anything.
    public let calibrated: Bool

    public init(calibrated: Bool = true) {
        self.calibrated = calibrated
    }

    /// Low enough, on a reading that can be trusted, to warn against trying more than once.
    public var isWeak: Bool { calibrated && (restingVolts ?? 99) < TwelveVoltLimits.mayNotStartVolts }

    /// The lowest voltage, when it can be trusted as evidence.
    public var evidenceVolts: Double? { calibrated ? lowestVolts : nil }

    public mutating func add(at: Date, volts: Double) {
        guard !isOver else { return }
        let start = began ?? at
        began = start
        let t = at.timeIntervalSince(start)
        let before = TwelveVoltAnalysis.median(points.map(\.volts))
        points.append(Point(seconds: t, volts: volts))
        switch phase {
        case .resting:
            if points.count > TwelveVoltLimits.minimumSamples, let before, Self.dropped(volts, from: before) || Self.risen(volts, from: before) {
                // Start was pressed before being asked for.
                restingVolts = before
                phase = .waiting
                react(at: at, volts: volts)
            } else if t >= Self.restingSeconds, points.count >= TwelveVoltLimits.minimumSamples {
                restingVolts = TwelveVoltAnalysis.median(points.map(\.volts))
                phase = .waiting
            }
        case .waiting:
            react(at: at, volts: volts)
            if phase == .waiting, t > Self.waitFor { phase = .noStart }
        case .starting:
            lowestVolts = min(lowestVolts ?? volts, volts)
            react(at: at, volts: volts)
            if phase == .starting, let dropAt, at.timeIntervalSince(dropAt) > Self.giveUpAfter { phase = .finished }
        case .settling(let since):
            // The dip can come just after READY shows. None seen stays none: the charging voltage isn't one.
            if at.timeIntervalSince(since) < 10, let restingVolts, Self.dropped(volts, from: restingVolts) {
                lowestVolts = min(lowestVolts ?? volts, volts)
            }
            if at.timeIntervalSince(since) >= Self.settleSeconds {
                settledVolts = TwelveVoltAnalysis.median(points.suffix(5).map(\.volts))
                phase = .finished
            }
        case .finished, .noStart:
            break
        }
    }

    /// The car says READY.
    public mutating func ready(at: Date) {
        switch phase {
        case .resting, .waiting, .starting: started(at: at, fromVoltage: false)
        case .settling where readyFromVoltage: started(at: at, fromVoltage: false)
        default: break
        }
    }

    private static func dropped(_ v: Double, from resting: Double) -> Bool { resting - v >= dropVolts - 0.001 }
    private static func risen(_ v: Double, from resting: Double) -> Bool { v - resting >= riseVolts - 0.001 }

    private mutating func react(at: Date, volts: Double) {
        guard let restingVolts else { return }
        if Self.risen(volts, from: restingVolts) {
            started(at: at, fromVoltage: true)
        } else if phase == .waiting, Self.dropped(volts, from: restingVolts) {
            dropAt = at
            lowestVolts = volts
            phase = .starting
        }
    }

    /// READY: works back to the dip that led to it. A door opened a minute before isn't part of the start.
    private mutating func started(at: Date, fromVoltage: Bool) {
        guard let began else { return }
        if restingVolts == nil { restingVolts = TwelveVoltAnalysis.median(points.map(\.volts)) }
        readyFromVoltage = fromVoltage
        phase = .settling(since: at)
        let end = at.timeIntervalSince(began)
        let window = points.filter { $0.seconds >= end - Self.startWindow && $0.seconds <= end }
        guard let low = window.min(by: { $0.volts < $1.volts }) else { return }
        let earlier = window.filter { $0.seconds < low.seconds }
        guard let level = earlier.map(\.volts).max(), Self.dropped(low.volts, from: level),
              let last = earlier.last(where: { $0.volts >= level - 0.101 }) else {
            // No dip in the last few seconds: READY came without one that could be seen.
            secondsToReady = nil
            if dropAt.map({ at.timeIntervalSince($0) > Self.startWindow }) ?? true { lowestVolts = nil }
            return
        }
        // Between the last reading before the fall and the first in it, nobody knows: take the earlier.
        lowestVolts = low.volts
        secondsToReady = max(0, end - last.seconds)
    }

    public var samplesPerSecond: Double {
        guard let last = points.last, last.seconds > 0 else { return 0 }
        return Double(points.count - 1) / last.seconds
    }

    public static let samplingNote = "The adapter reads in steps of 0.1 V, several times a second at best, so very short dips can be missed."
}
