import Foundation

/// What the car is doing, as far as its 12 V system is concerned.
public enum CarPower: String, Codable, Sendable {
    /// READY to drive: the high-voltage relay closed and the ignition on, so the ICCU should charge.
    case ready
    /// Plugged in and charging: the relay closed with the ignition off. The ICCU looks after the 12 V too.
    case charging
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
    public var highVoltageOn: Bool { self == .ready || self == .charging }

    public var words: String {
        switch self {
        case .ready: return "READY"
        case .charging: return "Plugged in, charging"
        case .on: return "On, not READY"
        case .awake: return "Off, still awake"
        case .asleep: return "Off, asleep"
        case .unknown: return "Unknown"
        }
    }

    /// The sensors `init(values:)` reads.
    public static let sensorIDs = ["hvRelay", "bmsIgnition", "ignition", "ldcInputVolts", "speed"]

    /// From one round of readings. READY needs the BMS to say both that the high-voltage relay is closed
    /// and that the ignition is on (OVMS tells driving from charging the same way), and a second module to
    /// agree: the gateway's ignition flag, the car moving, or the ICCU seeing the main battery's voltage.
    /// The gateway's flag alone is no proof, so without the BMS the state is unknown.
    public init(values: [String: Double]) {
        guard let relay = values["hvRelay"], let bms = values["bmsIgnition"] else {
            self = .unknown
            return
        }
        let gateway = values["ignition"].map { $0 >= 0.5 }
        let moving = (values["speed"] ?? 0) > 0
        switch (relay >= 0.5, bms >= 0.5) {
        case (true, true):
            if gateway == false && !moving { self = .unknown; return }
            let agrees = gateway == true || moving || (values["ldcInputVolts"] ?? 0) > 300
            self = agrees ? .ready : .unknown
        case (true, false):
            self = gateway == true ? .unknown : .charging
        case (false, let ignition):
            self = ignition || gateway == true ? .on : .awake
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
    /// Resting voltage means something after this long off, s.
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
    /// Measured by the adapter at the OBD port.
    public var portVolts: Double?

    public init(at: Date, power: CarPower, iccu: ICCU.Reading? = nil, iccuAt: Date? = nil, bmsVolts: Double? = nil, portVolts: Double? = nil) {
        self.at = at
        self.iccuAt = iccu == nil ? nil : iccuAt ?? at
        self.power = power
        self.iccu = iccu
        self.bmsVolts = bmsVolts
        self.portVolts = portVolts
    }

    /// The car's own reading where there is one, else the adapter's.
    public var volts: Double? { iccu?.batteryVolts ?? bmsVolts ?? portVolts }

    /// From live readings by sensor id. `power` is left to the caller for a silent car.
    public init(at: Date, values: [String: Double], iccuAt: Date? = nil, portVolts: Double?, power: CarPower? = nil) {
        var r = ICCU.Reading()
        r.ldcTempC = values["ldcTemp"]
        r.ldcVolts = values["ldcVolts"]
        r.ldcAmps = values["ldcAmps"]
        r.ldcInputVolts = values["ldcInputVolts"]
        r.batteryAmps = values["aux12Amps"]
        r.batterySocPercent = values["aux12Soc"]
        r.batteryVolts = values["aux12Volts"]
        r.batteryTempC = values["aux12Temp"]
        self.init(at: at, power: power ?? CarPower(values: values), iccu: r.isEmpty ? nil : r, iccuAt: iccuAt, bmsVolts: values["bms12Volts"], portVolts: portVolts)
    }

    /// The live sensors a sample needs.
    public static let sensorIDs = CarPower.sensorIDs
        + ["aux12Volts", "aux12Amps", "aux12Soc", "aux12Temp", "ldcVolts", "ldcAmps", "ldcTemp", "carLoad12", "bms12Volts"]
}

/// One visit to the car, kept for the trend.
public struct TwelveVoltSnapshot: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var date: Date
    /// The car's VIN, or its model when it gave none.
    public var car: String
    public var power: CarPower
    /// Off long enough for the voltage to mean something; nil when that isn't known.
    public var rested: Bool?
    public var portVolts: Double?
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
        guard power.isOff, rested == true, let volts else { return false }
        return volts <= TwelveVoltLimits.lowVolts
    }
}

/// Is the car charging its 12 V battery, and how does the battery look? Worked out from a trend of
/// readings, never one, with the numbers behind it and what couldn't be checked.
public struct TwelveVoltAnalysis: Equatable, Sendable {
    public enum Verdict: String, Codable, Sendable, CaseIterable {
        case chargingNormally, toppedUp, notCharging, low, flat, suspect
        /// Off, and the voltage is where it should be. Says nothing about how it copes with a load.
        case restingNormal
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

    /// `offFor` is how long the car is known to have been off, nil when it isn't known. `history` is this
    /// car's earlier snapshots, oldest first.
    public init(samples: [TwelveVoltSample], now: Date, offFor: Double? = nil, codes: [TroubleCode]? = nil, silentModules: [String] = [], history: [TwelveVoltSnapshot] = [], startLowestVolts: Double? = nil, iccuUnsupported: Bool = false) {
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
        } else if let state, state.highVoltageOn {
            judgeCharging(trend, state: state, now: now, iccuUnsupported: iccuUnsupported)
        } else if let state, state.isOff {
            judgeResting(trend, offFor: offFor)
        } else {
            let volts = Self.median(trend.compactMap(\.volts))
            if let volts { reasons.append(String(format: "12 V battery at %.1f V.", volts)) }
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
        if verdict == .suspect || verdict == .low || verdict == .flat {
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

    private mutating func judgeCharging(_ trend: [TwelveVoltSample], state: CarPower, now: Date, iccuUnsupported: Bool) {
        typealias L = TwelveVoltLimits
        let samples = Self.iccuTrend(trend)
        // The BMS can go on answering after the ICCU falls silent: old readings say nothing about now.
        guard let last = samples.last, now.timeIntervalSince(last.at) <= L.staleAfter else {
            summary = "The car is \(state == .ready ? "READY" : "charging"), but the ICCU's 12 V readings aren't available."
            notChecked.append(iccuUnsupported
                ? "ICCU 12 V data: not available on this car."
                : "ICCU 12 V data: the module isn't answering. It may be asleep.")
            if let volts = Self.median(trend.compactMap(\.volts)) { reasons.append(String(format: "12 V system at %.1f V.", volts)) }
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

    private mutating func judgeResting(_ trend: [TwelveVoltSample], offFor: Double?) {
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
        guard volts <= L.aboveResting else {
            summary = "The voltage is too high for a car that's off: something is charging the 12 V battery."
            reasons.append(String(format: "%.1f V, with no answer from the car.", volts))
            notChecked.append("Whether the car is on: its modules aren't answering. Tap Retry with the car READY.")
            return
        }
        let fromPort = samples.last?.iccu?.batteryVolts == nil && samples.last?.bmsVolts == nil
        reasons.append(String(format: "%.1f V with the car off%@.", volts, fromPort ? ", measured at the OBD port" : ""))
        if fromPort { notChecked.append("Accuracy: cheap adapters can read a few tenths of a volt out.") }
        switch offFor {
        case let t? where t >= L.restedAfter && trend.last?.power == .asleep:
            reasons.append("The car has been off for a few hours, so this is a resting voltage.")
        case .some:
            notChecked.append("A rested voltage: the car was used or woken recently, which moves the reading. Read again after a few hours off.")
        case nil:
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
        let deep = [startLowestVolts].compactMap { $0 }.min() ?? recent.last { $0.startLowestVolts != nil }?.startLowestVolts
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
/// minute after READY.
public struct StartUpTest: Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public var seconds: Double
        public var volts: Double
    }

    public enum Phase: Equatable, Sendable {
        /// Measuring the resting voltage.
        case resting
        /// Too low to ask for a start.
        case tooWeak(Double)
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
    /// From the first drop to READY; nil when READY never showed.
    public private(set) var secondsToReady: Double?
    public private(set) var settledVolts: Double?
    private var began: Date?
    private var dropAt: Date?

    /// Resting readings before asking for a start.
    public static let restingSeconds = 5.0
    /// A drop this far below resting means Start was pressed, V.
    public static let dropVolts = 0.3
    public static let settleSeconds = 60.0
    /// Give up on READY after this long.
    public static let giveUpAfter = 120.0
    /// Or on Start being pressed.
    public static let waitFor = 300.0

    public var isOver: Bool {
        switch phase {
        case .finished, .noStart, .tooWeak: return true
        default: return false
        }
    }

    public init() {}

    public mutating func add(at: Date, volts: Double) {
        guard !isOver else { return }
        let start = began ?? at
        began = start
        let t = at.timeIntervalSince(start)
        points.append(Point(seconds: t, volts: volts))
        switch phase {
        case .resting:
            guard t >= Self.restingSeconds, points.count >= TwelveVoltLimits.minimumSamples else { return }
            let resting = TwelveVoltAnalysis.median(points.map(\.volts))!
            restingVolts = resting
            phase = resting < TwelveVoltLimits.flatVolts ? .tooWeak(resting) : .waiting
        case .waiting:
            if let restingVolts, volts <= restingVolts - Self.dropVolts {
                dropAt = at
                lowestVolts = volts
                phase = .starting
            } else if t > Self.waitFor {
                phase = .noStart
            }
        case .starting:
            lowestVolts = min(lowestVolts ?? volts, volts)
            if let dropAt, at.timeIntervalSince(dropAt) > Self.giveUpAfter { phase = .finished }
        case .settling(let since):
            // The dip can come just after READY shows. None seen stays none: the charging voltage isn't one.
            if let low = lowestVolts {
                lowestVolts = min(low, volts)
            } else if let restingVolts, volts <= restingVolts - Self.dropVolts {
                lowestVolts = volts
            }
            if at.timeIntervalSince(since) >= Self.settleSeconds {
                settledVolts = TwelveVoltAnalysis.median(points.suffix(5).map(\.volts))
                phase = .finished
            }
        case .tooWeak, .finished, .noStart:
            break
        }
    }

    /// The car says READY.
    public mutating func ready(at: Date) {
        switch phase {
        case .waiting:
            // Too quick to see at this sampling speed.
            phase = .settling(since: at)
        case .starting:
            secondsToReady = dropAt.map { max(0, at.timeIntervalSince($0)) }
            phase = .settling(since: at)
        default:
            break
        }
    }

    public var samplesPerSecond: Double {
        guard let last = points.last, last.seconds > 0 else { return 0 }
        return Double(points.count - 1) / last.seconds
    }

    public static let samplingNote = "The adapter reads the voltage a few times a second, so very short dips can be missed."
}
