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
    public static let lowVolts = 12.4
    public static let flatVolts = 12.0
    /// Load test advice stays up this long after a failed start, s.
    public static let failedStartWindow = 30 * 86400.0
    /// Resting voltage means something after this long off, and not charging, s.
    public static let restedAfter = 3 * 3600.0
    /// A start-up drop below this is deep, V.
    public static let deepDropVolts = 10.5
    /// Low resting readings, from separate visits, that make a battery suspect.
    public static let repeatedLows = 2
    /// No battery rests above this for long: something is charging it, so the car isn't off.
    public static let aboveResting = 13.2
    public static let separateVisits = 6 * 3600.0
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

    /// A low voltage after a proper rest.
    public var isLowAtRest: Bool {
        guard power.isOff, rested == true, let volts, batteryVolts != nil || portCalibrated == true else { return false }
        return volts <= TwelveVoltLimits.lowVolts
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
        let judged = verdict != .cantTell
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
        /// Low with the car off, but it hasn't had the hours of rest that would make that mean much.
        case lowNotRested
        /// A good voltage soon after charging, which flatters any battery.
        case recentlyCharging
        case cantTell
    }

    public var verdict: Verdict
    public var title: String
    /// In plain English, one or two sentences.
    public var summary: String
    public var reasons: [String]
    public var nextSteps: [String]
    public var notChecked: [String]

    /// Needs dealing with before relying on the car.
    public var isUrgent: Bool { verdict == .notCharging || verdict == .flat }

    /// Shown with every verdict.
    public static let loadTestNote = "OBD can't load test a battery. Only a proper load test shows whether it still holds its charge under load."

    static let dontRely = "Don't rely on the car for a journey: if the 12 V battery runs down while driving, the car can lose drive power."

    /// `offFor` is how long the car is known to have been off, nil when it isn't known. `chargedAgo` is how
    /// long since its 12 V battery was last known to be charging, by driving, a charger or a top-up.
    /// `failedStartAgo` is how long since the user says it failed to start. `history` is this car's earlier
    /// snapshots, oldest first.
    public init(samples: [TwelveVoltSample], now: Date, offFor: Double? = nil, chargedAgo: Double? = nil, failedStartAgo: Double? = nil, codes: [TroubleCode]? = nil, silentModules: [String] = [], history: [TwelveVoltSnapshot] = [], startLowestVolts: Double? = nil, iccuUnsupported: Bool = false) {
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
            judgeResting(trend, offFor: offFor, chargedAgo: chargedAgo)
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

        judgeHistory(history, now: now, startLowestVolts: startLowestVolts)
        judgeCodes(codes, silent: silentModules)
        let failedStart = failedStartAgo.map { (0...L.failedStartWindow).contains($0) } ?? false
        if failedStart, let ago = failedStartAgo {
            let days = Int(ago / 86400)
            reasons.append("It failed to start \(days == 0 ? "in the last day" : days == 1 ? "yesterday" : "\(days) days ago"), as you marked.")
        }
        if verdict == .suspect || verdict == .low || verdict == .flat || failedStart {
            nextSteps.append("Have the 12 V battery load tested by a dealer, garage or battery shop.")
        }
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
            summary = "The car is \(state == .ready ? "READY" : state == .charging ? "charging" : "off with its high voltage on"), but the ICCU's 12 V readings aren't available."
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
            nextSteps.append("To judge the battery itself, read it again after the car has been off for a few hours.")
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
            ? "The car is plugged in but the 12 V readings don't show clear charging. Check again with the car READY."
            : state == .toppingUp
            ? "The car is off with its high voltage on, but the 12 V readings don't show clear charging."
            : "The readings don't clearly show charging or a fault."
        if !L.chargingVolts.contains(output) {
            reasons.append(String(format: "ICCU output isn't in the usual charging range of %.1f–%.1f V.", L.chargingVolts.lowerBound, L.chargingVolts.upperBound))
        } else {
            reasons.append("The ICCU is running, but the car is drawing more than it puts out.")
        }
        nextSteps.append("Keep the car READY and this screen open for a minute or two.")
    }

    /// Since when the battery has been carrying the car with the converter idle; nil when it isn't now.
    /// A stray reading or two doesn't restart the count.
    static func draining(_ samples: [TwelveVoltSample]) -> Date? {
        typealias L = TwelveVoltLimits
        func idle(_ s: TwelveVoltSample) -> Bool {
            guard let r = s.iccu, let ldc = r.ldcAmps, let amps = r.batteryAmps, let soc = r.batterySocPercent else { return false }
            return ldc < L.idleAmps && amps < -0.5 && soc < L.toppedUpSoc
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

    /// Whether a voltage with the car off says much: hours since it was used or charged, and asleep.
    public static func isRested(_ power: CarPower?, offFor: Double?, chargedAgo: Double?) -> Bool {
        typealias L = TwelveVoltLimits
        return power == .asleep && (offFor ?? 0) >= L.restedAfter && (chargedAgo ?? .infinity) >= L.restedAfter
    }

    private mutating func judgeResting(_ trend: [TwelveVoltSample], offFor: Double?, chargedAgo: Double?) {
        typealias L = TwelveVoltLimits
        let samples = trend.filter { $0.volts != nil }
        guard !samples.isEmpty else {
            summary = "The car is off and there's no voltage reading."
            notChecked.append("Voltage at the OBD port: this adapter can't measure it.")
            return
        }
        guard Self.enough(samples), let volts = Self.median(samples.suffix(10).compactMap(\.volts)) else {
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
        guard volts <= L.aboveResting else {
            summary = "The voltage is too high for a car that's off: something is charging the 12 V battery."
            if let line = TwelveVoltSample.line(samples) { reasons.append(line) }
            notChecked.append("Whether the car is on: its modules aren't answering. Tap Retry with the car READY.")
            return
        }
        let fromPort = samples.last?.voltsFromPort == true
        reasons.append(String(format: "%.1f V with the car off%@.", volts, fromPort ? ", at the OBD port, corrected for this adapter" : ""))
        let rested = Self.isRested(trend.last?.power, offFor: offFor, chargedAgo: chargedAgo)
        let charged = chargedAgo.map { $0 < L.restedAfter } ?? false
        if rested {
            reasons.append("The car has been off for a few hours, so this is a resting voltage.")
        } else if charged {
            notChecked.append("A rested voltage: the 12 V battery was charging in the last few hours, which holds its voltage up.")
        } else if trend.last?.power == .awake {
            notChecked.append("A rested voltage: the car is still awake, and its computers pull the voltage down.")
        } else if offFor != nil {
            notChecked.append("A rested voltage: the car was used or woken recently, which moves the reading. Read again after a few hours off.")
        } else {
            notChecked.append("Whether the battery has rested: the app doesn't know how long the car has been off. Unlocking or opening the car wakes it.")
        }
        notChecked.append("Charging: only visible with the car READY.")

        if volts < L.flatVolts {
            verdict = .flat
            title = "Flat or nearly flat"
            summary = "The 12 V battery is very low. The car may not unlock, start or stay awake."
            nextSteps = [
                "Charge or jump the 12 V battery as the owner's manual describes, or call your breakdown service.",
                "If it starts, check here that it's charging before you rely on it.",
            ]
        } else if volts <= L.lowVolts, !rested {
            verdict = .lowNotRested
            title = "Low, but not rested"
            summary = "Check again after a few hours. A 12 V battery can read low for a while when the car is awake or has just been used."
            if charged { reasons.append("It's low even though it was charging in the last few hours, which makes a weak battery more likely.") }
            nextSteps.append("Lock the car, leave it for at least 3 hours without charging, then read it again.")
            nextSteps.append("Next time it's READY, check here that it's charging.")
        } else if charged {
            verdict = .recentlyCharging
            title = "Recently charging"
            summary = "Charging tops up the 12 V battery too, so a good voltage now doesn't show that it's healthy or that it holds its charge."
            nextSteps.append("Read it again at least 3 hours after charging or driving, with the car locked.")
        } else if volts <= L.lowVolts {
            verdict = .low
            title = "Low battery"
            summary = "The 12 V battery is lower than a rested, charged battery should be."
            nextSteps.append("Switch the car to READY and check here that it's charging.")
        } else {
            verdict = .restingNormal
            title = "Voltage looks normal"
            summary = "The 12 V battery's voltage is normal for a car that's off. That alone doesn't prove the battery is good."
            nextSteps.append("Switch the car to READY to check that it charges.")
        }
    }

    // MARK: Earlier visits and codes

    private mutating func judgeHistory(_ history: [TwelveVoltSnapshot], now: Date, startLowestVolts: Double?) {
        typealias L = TwelveVoltLimits
        let recent = history.filter { now.timeIntervalSince($0.date) <= L.historyWindow }
        var lows: [TwelveVoltSnapshot] = []
        for s in recent where s.isLowAtRest && s.date.timeIntervalSince(lows.last?.date ?? .distantPast) >= L.separateVisits { lows.append(s) }
        let chargesNormally = verdict == .chargingNormally || verdict == .toppedUp
            || recent.contains { $0.verdict == .chargingNormally || $0.verdict == .toppedUp }
        let deep = [startLowestVolts].compactMap { $0 }.min() ?? recent.last { $0.startLowestVolts != nil && $0.portCalibrated == true }?.startLowestVolts
        let deepDrop = deep.map { $0 < L.deepDropVolts } ?? false
        guard lows.count >= L.repeatedLows || deepDrop else { return }
        if lows.count >= L.repeatedLows {
            let lowest = lows.compactMap(\.volts).min() ?? 0
            reasons.append(String(format: "Low after resting on %d separate visits (down to %.1f V).", lows.count, lowest))
        }
        if deepDrop, let deep { reasons.append(String(format: "Dropped to %.1f V while starting up.", deep)) }
        guard chargesNormally else {
            notChecked.append("Whether the car charges the battery normally: until that's seen, the charger could be the cause.")
            return
        }
        // What's happening now matters more, or isn't clear: say that instead.
        guard ![.notCharging, .flat, .cantTell].contains(verdict) else { return }
        if verdict == .chargingNormally { reasons.append("The car is charging it normally now.") }
        verdict = .suspect
        title = "Suspect battery"
        summary = "The car charges its 12 V battery normally, but the battery doesn't seem to hold it."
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
    public var isWeak: Bool { calibrated && (restingVolts ?? 99) < TwelveVoltLimits.flatVolts }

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
