import Foundation

/// A record that belongs to one car.
public protocol CarRecord: Codable, Identifiable, Sendable where ID == UUID {
    /// The car's VIN, or its model when it gave none.
    var car: String { get set }
    var date: Date { get }
}

/// A 12 V battery fitted to the car. Everything read from `date` on is this battery's.
public struct FittedBattery: CarRecord, Equatable {
    public var id = UUID()
    public var car: String
    public var date: Date
    public var make: String
    public var model: String

    public init(car: String, date: Date, make: String, model: String) {
        self.car = car
        self.date = date
        self.make = make
        self.model = model
    }

    public var name: String {
        let n = [make, model].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        return n.isEmpty ? "New battery" : n
    }
}

/// A load test done with a proper tester, typed in by the owner.
public struct LoadTest: CarRecord, Equatable {
    public enum Verdict: String, Codable, CaseIterable, Sendable, Identifiable {
        case good, goodRecharge, retest, replace, badCell

        public var id: String { rawValue }

        /// As testers print it.
        public var words: String {
            switch self {
            case .good: return "Good"
            case .goodRecharge: return "Good, recharge"
            case .retest: return "Charge and retest"
            case .replace: return "Replace"
            case .badCell: return "Bad cell"
            }
        }

        public var failed: Bool { self == .replace || self == .badCell }
        public var passed: Bool { self == .good || self == .goodRecharge }
    }

    public var id = UUID()
    public var car: String
    public var date: Date
    public var volts: Double?
    public var measuredCCA: Double?
    public var ratedCCA: Double?
    public var healthPercent: Double?
    public var milliohms: Double?
    public var verdict: Verdict
    /// Tested disconnected from the car.
    public var offCar: Bool
    /// File name of a photo of the result.
    public var photo: String?

    public init(car: String, date: Date, volts: Double? = nil, measuredCCA: Double? = nil, ratedCCA: Double? = nil, healthPercent: Double? = nil, milliohms: Double? = nil, verdict: Verdict, offCar: Bool = true, photo: String? = nil) {
        self.car = car
        self.date = date
        self.volts = volts
        self.measuredCCA = measuredCCA
        self.ratedCCA = ratedCCA
        self.healthPercent = healthPercent
        self.milliohms = milliohms
        self.verdict = verdict
        self.offCar = offCar
        self.photo = photo
    }

    public static let note = "This test measures cranking power, not how much charge the battery holds. A battery can pass and still run flat too soon."

    /// "12.62 V · 462 of 540 A · 85% · 5.84 mΩ"
    public var figures: String {
        var parts: [String] = []
        if let volts { parts.append(String(format: "%.2f V", volts)) }
        if let measuredCCA {
            parts.append(ratedCCA.map { String(format: "%.0f of %.0f A CCA", measuredCCA, $0) } ?? String(format: "%.0f A CCA", measuredCCA))
        } else if let ratedCCA {
            parts.append(String(format: "rated %.0f A CCA", ratedCCA))
        }
        if let healthPercent { parts.append(String(format: "%.0f%% health", healthPercent)) }
        if let milliohms { parts.append(String(format: "%.2f mΩ", milliohms)) }
        return parts.isEmpty ? "No figures entered" : parts.joined(separator: " · ")
    }
}

/// A time the car wouldn't start.
public struct StartIncident: CarRecord, Equatable {
    public enum Outcome: String, Codable, CaseIterable, Sendable, Identifiable {
        case unknown, startedAfterWait, jumpStarted, breakdown, other

        public var id: String { rawValue }

        public var words: String {
            switch self {
            case .unknown: return "Not said"
            case .startedAfterWait: return "Started after a wait"
            case .jumpStarted: return "Started with a jump pack"
            case .breakdown: return "Breakdown service called"
            case .other: return "Something else"
            }
        }
    }

    public struct Reading: Codable, Equatable, Sendable {
        public var date: Date
        public var volts: Double
        /// Measured by the adapter rather than given by the car.
        public var fromPort: Bool
        /// The adapter's reading had been checked against the car's.
        public var checked: Bool

        public init(date: Date, volts: Double, fromPort: Bool, checked: Bool) {
            self.date = date
            self.volts = volts
            self.fromPort = fromPort
            self.checked = checked
        }

        public var words: String {
            String(format: "%.1f V ", volts) + (fromPort ? (checked ? "at the OBD port, corrected" : "at the OBD port, not checked against the car") : "from the car")
        }
    }

    public var id = UUID()
    public var car: String
    public var date: Date
    /// Added afterwards rather than recorded as it happened.
    public var addedLater: Bool
    public var readings: [Reading] = []
    /// Nil until read.
    public var codes: [TroubleCode]?
    public var codesAt: Date?
    public var silentModules: [String] = []
    public var lastCharge: Date?
    public var lastDrive: Date?
    /// When the car was locked and left before trying again.
    public var waitBegan: Date?
    public var outcome: Outcome = .unknown
    public var notes = ""

    /// A module asleep for this long is worth another try, s.
    public static let waitLeast = 5 * 60.0
    public static let waitMost = 10 * 60.0
    /// Readings kept, so an app left open doesn't fill the file.
    public static let readingLimit = 60

    public init(car: String, date: Date, addedLater: Bool = false) {
        self.car = car
        self.date = date
        self.addedLater = addedLater
    }

    /// Keeps the first reading straight away, then one whenever it moves or half a minute has gone by.
    public mutating func note(_ reading: Reading) {
        if let last = readings.last {
            guard abs(last.volts - reading.volts) >= 0.2 || reading.date.timeIntervalSince(last.date) >= 30 else { return }
        }
        // The first is what the car failed on: it's never dropped.
        if readings.count >= Self.readingLimit { readings.remove(at: 1) }
        readings.append(reading)
    }
}

/// What a scan for trouble codes found, kept with its date.
public struct CodeScan: CarRecord, Equatable {
    public var id = UUID()
    public var car: String
    public var date: Date
    /// Modules that gave their list, empty or not. Only these say a code has gone.
    public var answered: [UInt16]
    /// The standard OBD-II lists were read too.
    public var emissionRead: Bool
    public var codes: [TroubleCode]
    /// Typed in by the owner: says a code was there, and nothing about any other.
    public var addedByHand: Bool
    /// Read straight after the owner cleared the codes with this app.
    public var cleared: Bool?

    public init(car: String, date: Date, answered: [UInt16], emissionRead: Bool = false, codes: [TroubleCode], addedByHand: Bool = false) {
        self.car = car
        self.date = date
        self.answered = answered
        self.emissionRead = emissionRead
        self.codes = codes
        self.addedByHand = addedByHand
    }

    public init(car: String, date: Date, modules: [Diagnostics.ModuleCodes], emission: [TroubleCode]? = nil) {
        self.init(car: car, date: date, answered: modules.filter { !$0.unreadable }.map(\.ecu.header), emissionRead: emission != nil, codes: modules.flatMap(\.codes) + (emission ?? []))
    }

    /// Whether this scan can say if `code` is there.
    func covers(_ code: TroubleCode) -> Bool {
        if codes.contains(where: { $0.id == code.id }) { return true }
        guard !addedByHand else { return false }
        return code.source == .module ? answered.contains(code.ecuHeader) : emissionRead
    }
}

/// One code across every scan.
public struct CodeHistory: Equatable, Sendable, Identifiable {
    /// As last seen.
    public var code: TroubleCode
    public var firstSeen: Date
    public var lastSeen: Date
    /// The first later scan in which its module answered without it. Nil while it's still there.
    public var goneBy: Date?
    /// A battery was fitted between the last sighting and its going: disconnecting one can erase codes.
    public var batteryChanged: Bool
    /// The owner cleared it with this app.
    public var cleared = false
    /// The last time its module was asked and answered.
    public var checked: Date

    public var id: String { code.id }
    public var isPresent: Bool { goneBy == nil }

    /// Every code ever seen, the ones still there first, then the newest.
    public static func from(_ scans: [CodeScan], batteries: [FittedBattery] = []) -> [CodeHistory] {
        // "P0D94" typed without its suffix is the P0D94-92 the same module gave.
        let read = scans.filter { !$0.addedByHand }.flatMap(\.codes)
        let ordered = scans.sorted { $0.date < $1.date }.map { scan -> CodeScan in
            guard scan.addedByHand else { return scan }
            var scan = scan
            scan.codes = scan.codes.map { c in
                guard c.failureType == 0, let full = read.first(where: { $0.code == c.code && $0.ecuHeader == c.ecuHeader && $0.source == c.source }) else { return c }
                var c = c
                c.failureType = full.failureType
                return c
            }
            return scan
        }
        var out: [String: CodeHistory] = [:]
        for scan in ordered {
            for code in scan.codes {
                var h = out[code.id] ?? CodeHistory(code: code, firstSeen: scan.date, lastSeen: scan.date, goneBy: nil, batteryChanged: false, checked: scan.date)
                h.code = code
                h.lastSeen = scan.date
                h.goneBy = nil
                h.batteryChanged = false
                h.cleared = false
                h.checked = scan.date
                out[code.id] = h
            }
            for (id, var h) in out where !scan.codes.contains(where: { $0.id == id }) && scan.covers(h.code) {
                h.checked = scan.date
                if h.goneBy == nil {
                    h.goneBy = scan.date
                    h.cleared = scan.cleared == true
                    h.batteryChanged = !h.cleared && batteries.contains { $0.date >= h.lastSeen && $0.date <= scan.date }
                }
                out[id] = h
            }
        }
        return out.values.sorted {
            $0.isPresent != $1.isPresent ? $0.isPresent : $0.lastSeen != $1.lastSeen ? $0.lastSeen > $1.lastSeen : $0.id < $1.id
        }
    }

    /// "P0D94-92" → its code and failure type; nil when it isn't one.
    public static func parse(_ text: String) -> (code: String, failureType: UInt8)? {
        let parts = text.uppercased().filter { !$0.isWhitespace }.split(separator: "-", omittingEmptySubsequences: false)
        guard let code = parts.first, code.count == 5, parts.count <= 2 else { return nil }
        let c = Array(code)
        guard "PCBU".contains(c[0]), "0123".contains(c[1]), c[2...].allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        guard parts.count == 2 else { return (String(code), 0) }
        guard parts[1].count == 2, let type = UInt8(parts[1], radix: 16) else { return nil }
        return (String(code), type)
    }

    /// Why it's gone, when that's known.
    public var goneWhy: String {
        cleared ? ", when you cleared the codes" : batteryChanged ? ", after the 12 V battery was replaced" : ""
    }

    public static let saveFirst = "Read and save the codes before you disconnect the 12 V battery: disconnecting it can erase them."
}

/// Everything kept about the 12 V battery besides its readings.
public struct TwelveVoltLog: Codable, Equatable, Sendable {
    public var batteries: [FittedBattery] = []
    public var loadTests: [LoadTest] = []
    public var incidents: [StartIncident] = []
    public var scans: [CodeScan] = []

    public static let scansPerCar = 200

    public init() {}

    private enum CodingKeys: String, CodingKey { case batteries, loadTests, incidents, scans }

    /// Lenient: one bad record is skipped, not fatal, and a missing list is empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func list<T: Codable>(_ key: CodingKeys) -> [T] { ((try? c.decodeIfPresent(LossyArray<T>.self, forKey: key)) ?? nil)?.elements ?? [] }
        batteries = list(.batteries)
        loadTests = list(.loadTests)
        incidents = list(.incidents)
        scans = list(.scans)
    }

    /// One car's records, each oldest first.
    public func car(_ car: String) -> TwelveVoltLog {
        var out = TwelveVoltLog()
        out.batteries = batteries.filter { $0.car == car }.sorted { $0.date < $1.date }
        out.loadTests = loadTests.filter { $0.car == car }.sorted { $0.date < $1.date }
        out.incidents = incidents.filter { $0.car == car }.sorted { $0.date < $1.date }
        out.scans = scans.filter { $0.car == car }.sorted { $0.date < $1.date }
        return out
    }

    public var isEmpty: Bool { batteries.isEmpty && loadTests.isEmpty && incidents.isEmpty && scans.isEmpty }

    /// Everything in `mine`, plus what's only in the file.
    public static func merging(file: TwelveVoltLog, mine: TwelveVoltLog) -> TwelveVoltLog {
        func join<T: CarRecord>(_ a: [T], _ b: [T]) -> [T] {
            let ids = Set(b.map(\.id))
            return a.filter { !ids.contains($0.id) } + b
        }
        var out = TwelveVoltLog()
        out.batteries = join(file.batteries, mine.batteries)
        out.loadTests = join(file.loadTests, mine.loadTests)
        out.incidents = join(file.incidents, mine.incidents)
        out.scans = join(file.scans, mine.scans)
        return out
    }

    /// Replaces the record with the same id, or adds it.
    public static func upserting<T: CarRecord>(_ record: T, in list: [T]) -> [T] {
        var out = list
        if let i = out.firstIndex(where: { $0.id == record.id }) { out[i] = record } else { out.append(record) }
        return out
    }

    /// Adds a scan. The same answer again only moves the date on, but the first sighting is always kept.
    public mutating func add(_ scan: CodeScan) {
        let mine = scans.filter { $0.car == scan.car && !$0.addedByHand }.sorted { $0.date < $1.date }
        func same(_ a: CodeScan) -> Bool {
            a.answered == scan.answered && a.emissionRead == scan.emissionRead && a.codes == scan.codes
        }
        if !scan.addedByHand, scan.cleared != true, mine.count >= 2, let last = mine.last, last.cleared != true, same(last), same(mine[mine.count - 2]) {
            scans.removeAll { $0.id == last.id }
        }
        scans.append(scan)
        let kept = scans.filter { $0.car == scan.car && !$0.addedByHand }.sorted { $0.date < $1.date }
        if kept.count > Self.scansPerCar {
            // The oldest scans that saw nothing go first: a code once seen isn't forgotten.
            let drop = kept.first { $0.codes.isEmpty } ?? kept[0]
            scans.removeAll { $0.id == drop.id }
        }
    }

    /// Records filed under a model while the VIN hadn't been read go to `vin`, unless another car of that
    /// make is known. Nil when there's nothing to move.
    public func reuniting(vin: String, others: Set<String> = []) -> TwelveVoltLog? {
        guard let make = VIN(vin)?.make else { return nil }
        let cars = Set(batteries.map(\.car) + loadTests.map(\.car) + incidents.map(\.car) + scans.map(\.car)).union(others)
        guard cars.allSatisfy({ $0 == vin || VIN($0)?.make != make }) else { return nil }
        let models = Set(Vehicles.all.filter { $0.platform == .egmp && $0.make == make }.map(\.id))
        guard !cars.isDisjoint(with: models), !Set(batteries.map(\.car) + loadTests.map(\.car) + incidents.map(\.car) + scans.map(\.car)).isDisjoint(with: models) else { return nil }
        func moved<T: CarRecord>(_ list: [T]) -> [T] {
            list.map { r in
                guard models.contains(r.car) else { return r }
                var r = r
                r.car = vin
                return r
            }
        }
        var out = self
        out.batteries = moved(batteries)
        out.loadTests = moved(loadTests)
        out.incidents = moved(incidents)
        out.scans = moved(scans)
        return out
    }

    /// These records given to another car: the one it turned out to be.
    public func refiling(_ ids: Set<UUID>, to car: String) -> TwelveVoltLog {
        func moved<T: CarRecord>(_ list: [T]) -> [T] {
            list.map { r in
                guard ids.contains(r.id) else { return r }
                var r = r
                r.car = car
                return r
            }
        }
        var out = self
        out.batteries = moved(batteries)
        out.loadTests = moved(loadTests)
        out.incidents = moved(incidents)
        out.scans = moved(scans)
        return out
    }

    /// Every record's id.
    public var ids: Set<UUID> { Set(batteries.map(\.id) + loadTests.map(\.id) + incidents.map(\.id) + scans.map(\.id)) }

    // MARK: Batteries (on one car's records)

    /// The battery fitted at `date`; nil before the first one recorded.
    public func battery(at date: Date) -> FittedBattery? {
        batteries.filter { $0.date <= date }.max { $0.date < $1.date }
    }

    /// What to call the battery in the car at `date`; nil when none has ever been recorded, as there's
    /// nothing to tell apart.
    public func batteryLabel(at date: Date) -> String? {
        guard !batteries.isEmpty else { return nil }
        return battery(at: date)?.name ?? "Previous battery"
    }

    /// The readings of the battery in the car now.
    public func current(_ history: [TwelveVoltSnapshot], now: Date) -> [TwelveVoltSnapshot] {
        guard let fitted = battery(at: now) else { return history }
        return history.filter { ($0.since ?? $0.date) >= fitted.date }
    }

    public func currentLoadTests(now: Date) -> [LoadTest] {
        guard let fitted = battery(at: now) else { return loadTests.filter { $0.date <= now } }
        return loadTests.filter { $0.date >= fitted.date && $0.date <= now }
    }
}

/// After a battery change the car can take a while to work out the new one's charge.
public enum BatteryLearning: Equatable, Sendable {
    /// The car gives the charge %, or no change is recorded.
    case none
    case learning(drives: Int)
    /// Still no charge % after several drives.
    case overdue(drives: Int)

    /// Drives with no charge % before it's worth asking about.
    public static let enoughDrives = 5
    /// READY for this long is a drive, near enough, s.
    static let driveSeconds = 5 * 60.0

    /// `history` is the car's, oldest first. `missingNow` is whether the ICCU answers without the %.
    public static func status(battery: FittedBattery?, history: [TwelveVoltSnapshot], missingNow: Bool) -> BatteryLearning {
        guard let battery, missingNow else { return .none }
        var drives: [Date: Bool] = [:]
        for s in history where s.power == .ready && s.ldcVolts != nil {
            guard let since = s.since, since >= battery.date, s.date.timeIntervalSince(since) >= driveSeconds else { continue }
            // Given at any point in the drive counts as given.
            drives[since] = (drives[since] ?? false) || s.socPercent != nil
        }
        // It came back and went again: only the drives since then count.
        let missing = drives.sorted { $0.key < $1.key }.reversed().prefix { !$0.value }.count
        return missing >= enoughDrives ? .overdue(drives: missing) : .learning(drives: missing)
    }

    public static let learningText = "The car may still be learning the new battery"

    public var words: String? {
        switch self {
        case .none: return nil
        case .learning(let n):
            return Self.learningText + (n == 0 ? "." : ". No charge % on the \(n == 1 ? "one drive" : "\(n) drives") seen since the change.")
        case .overdue(let n):
            return "Still no charge % after \(n) drives since the battery was replaced. Ask a dealer whether the car's battery sensor has picked up the new battery."
        }
    }
}

/// With the car plugged in and charging: is the ICCU looking after the 12 V battery too?
public enum ChargingCheck: Equatable, Sendable {
    case toppingUp(volts: Double, amps: Double)
    /// Nearly full, so the car is resting the charger.
    case resting
    /// The ICCU answers, but isn't clearly charging the 12 V battery at the moment.
    case notNow
    /// The ICCU isn't answering. `volts` is what the BMS or the adapter says meanwhile.
    case notConfirmed(volts: Double?)

    /// Nil unless the car says it's plugged in and charging.
    public static func judge(_ samples: [TwelveVoltSample], now: Date) -> ChargingCheck? {
        typealias L = TwelveVoltLimits
        guard let last = samples.last, last.power == .charging, now.timeIntervalSince(last.at) <= L.staleAfter else { return nil }
        let iccu = TwelveVoltAnalysis.iccuTrend(samples)
        guard let seen = iccu.last, now.timeIntervalSince(seen.at) <= L.staleAfter, let r = seen.iccu else {
            // An adapter that hasn't been checked says nothing.
            return .notConfirmed(volts: last.bmsVolts ?? (last.portCalibrated ? last.portVolts : nil))
        }
        if TwelveVoltAnalysis.isCharging(iccu, now: now) {
            return .toppingUp(volts: r.ldcVolts ?? 0, amps: r.batteryAmps ?? 0)
        }
        if let soc = r.batterySocPercent, soc >= L.toppedUpSoc, (r.batteryVolts ?? last.bmsVolts ?? 0) >= L.toppedUpVolts { return .resting }
        return .notNow
    }

    public var title: String {
        switch self {
        case .toppingUp: return "Yes: the 12 V battery is being topped up too"
        case .resting: return "The 12 V battery is nearly full, so topping up is paused"
        case .notNow: return "Not being topped up at the moment"
        case .notConfirmed: return "Not confirmed"
        }
    }

    public var detail: String {
        switch self {
        case .toppingUp(let volts, let amps): return String(format: "ICCU output %.1f V, %+.1f A at the 12 V battery.", volts, amps)
        case .resting: return "This isn't a fault."
        case .notNow: return "The car may top it up in turns. Keep this screen open for a while and look again. This isn't a fault by itself."
        case .notConfirmed(let volts):
            let seen = volts.map { v in
                v >= TwelveVoltLimits.chargingVolts.lowerBound
                    ? String(format: " The 12 V side is at %.1f V, which suggests something is charging it.", v)
                    : String(format: " The 12 V side is at %.1f V.", v)
            } ?? ""
            return "The ICCU doesn't answer while the car is charging, so the app can't see. This isn't a fault." + seen
        }
    }
}

/// A start's lowest voltage against this car's own earlier ones. Cars differ, so there's no fixed limit.
public enum StartUpComparison: Equatable, Sendable {
    /// Too few earlier starts to compare with.
    case tooFew(Int)
    case usual(typical: Double)
    case lower(typical: Double)

    public static let needed = 3
    /// Below the usual by this much is worth a mention, V.
    public static let notable = 0.5

    /// `history` is the car's own; readings from unchecked adapters don't count.
    public static func of(_ lowest: Double, history: [TwelveVoltSnapshot]) -> StartUpComparison {
        let past = history.filter { $0.portCalibrated == true }.compactMap(\.startLowestVolts)
        guard past.count >= needed, let typical = TwelveVoltAnalysis.median(past) else { return .tooFew(past.count) }
        return typical - lowest >= notable - 0.001 ? .lower(typical: typical) : .usual(typical: typical)
    }

    public var words: String {
        switch self {
        case .tooFew(let n): return "No comparison yet: \(n) of \(Self.needed) earlier starts recorded on this car."
        case .usual(let v): return String(format: "About usual for this car (typically %.1f V).", v)
        case .lower(let v): return String(format: "Lower than usual for this car (typically %.1f V). One start proves nothing: see if it happens again.", v)
        }
    }
}

/// One line of a car's 12 V story, marked with who says so.
public struct TimelineEntry: Equatable, Sendable, Identifiable {
    public enum Source: String, Sendable, CaseIterable {
        case car, adapter, owner, app

        public var words: String {
            switch self {
            case .car: return "Reported by the car"
            case .adapter: return "Measured by the adapter"
            case .owner: return "Recorded by the owner"
            case .app: return "Concluded by the app"
            }
        }
    }

    public var id: String
    public var date: Date
    public var source: Source
    public var title: String
    public var detail: String

    /// What happened, oldest first: readings, codes appearing and going, incidents, load tests and battery
    /// changes. Never what the app made of them. `log` is one car's.
    public static func all(history: [TwelveVoltSnapshot], log: TwelveVoltLog) -> [TimelineEntry] {
        var out: [TimelineEntry] = []
        for s in history {
            guard let volts = s.volts else { continue }
            var parts = [String(format: "12 V battery %.1f V", volts)]
            if s.batteryVolts == nil { parts = [String(format: "%.1f V at the OBD port (%@)", volts, s.portCalibrated == true ? "corrected" : "not checked")] }
            if let a = s.batteryAmps { parts.append(String(format: "%+.1f A", a)) }
            if let soc = s.socPercent { parts.append(String(format: "%.0f%% charged", soc)) }
            if let v = s.ldcVolts { parts.append(String(format: "ICCU output %.1f V", v)) }
            out.append(TimelineEntry(id: "s\(s.id)", date: s.date, source: s.batteryVolts == nil ? .adapter : .car, title: s.power.words, detail: parts.joined(separator: ", ")))
            if let low = s.startLowestVolts {
                out.append(TimelineEntry(id: "l\(s.id)", date: s.date.addingTimeInterval(1), source: .adapter, title: "Start-up test", detail: String(format: "Lowest %.1f V while starting, at the OBD port", low)))
            }
        }
        let typed = Set(log.scans.filter(\.addedByHand).flatMap { scan in scan.codes.map { "\($0.id)\(scan.date.timeIntervalSince1970)" } })
        for h in CodeHistory.from(log.scans, batteries: log.batteries) {
            let module = ECU.named(h.code.ecuHeader).name
            let meaning = h.code.meaning ?? "meaning unknown"
            let byHand = typed.contains("\(h.code.id)\(h.firstSeen.timeIntervalSince1970)")
            out.append(TimelineEntry(id: "c\(h.id)", date: h.firstSeen, source: byHand ? .owner : .car, title: "Code \(h.code.displayCode)", detail: "\(module): \(meaning). \(byHand ? "Added by hand" : h.code.activityText)"))
            if let gone = h.goneBy {
                out.append(TimelineEntry(id: "g\(h.id)", date: gone, source: .car, title: "Code \(h.code.displayCode) no longer present", detail: module + (h.cleared ? ". The owner cleared the codes with this app." : h.batteryChanged ? ". The 12 V battery was replaced in between, which can erase codes." : ".")))
            }
        }
        for i in log.incidents {
            var parts: [String] = []
            if let first = i.readings.first { parts.append(first.words) }
            if i.outcome != .unknown { parts.append(i.outcome.words) }
            if !i.notes.isEmpty { parts.append(i.notes) }
            out.append(TimelineEntry(id: "i\(i.id)", date: i.date, source: .owner, title: "Wouldn't start", detail: parts.joined(separator: ". ")))
        }
        for t in log.loadTests {
            out.append(TimelineEntry(id: "t\(t.id)", date: t.date, source: .owner, title: "Load test: \(t.verdict.words)", detail: [log.batteryLabel(at: t.date), t.figures, t.offCar ? "tested off the car" : nil].compactMap { $0 }.joined(separator: ". ")))
        }
        for b in log.batteries {
            out.append(TimelineEntry(id: "b\(b.id)", date: b.date, source: .owner, title: "12 V battery replaced", detail: b.name))
        }
        return out.sorted { $0.date != $1.date ? $0.date < $1.date : $0.id < $1.id }
    }
}
