import Foundation

/// How far out one adapter's own voltage reading (ATRV) is, learned by comparing it with the car's while
/// both are live. Adapters are rarely calibrated: one read 13.3 V with the battery at 14.3 V.
public struct PortCalibration: Codable, Equatable, Sendable {
    /// Add this to the adapter's reading; nil until learned.
    public private(set) var offset: Double?
    public private(set) var learnedAt: Date?
    private var pairs: [Pair] = []
    /// Everything seen, to catch an adapter whose reading never moves.
    private var rawSeen: Range?
    private var carSeen: Range?
    /// Every reading of the adapter's, with the car answering or not.
    private var everRaw: Range?

    private struct Pair: Codable, Equatable, Sendable {
        var at: Date
        var raw: Double
        var car: Double
    }

    private struct Range: Codable, Equatable, Sendable {
        var low: Double
        var high: Double

        mutating func add(_ v: Double) {
            low = min(low, v)
            high = max(high, v)
        }

        var width: Double { high - low }
    }

    /// Readings, and the time they span, before trusting the difference.
    public static let minimumPairs = 8
    public static let minimumSeconds = 20.0
    /// More than this isn't calibration, it's a fault.
    public static let largestOffset = 2.5
    /// The differences must agree this closely, V.
    static let agreement = 0.4
    static let keep = 40

    public init() {}

    /// Already known, for the demo and tests.
    public init(offset: Double) {
        self.offset = offset
        everRaw = Range(low: 11, high: 15)
    }

    /// Any reading, to see that the adapter's figure moves at all.
    public mutating func observe(_ raw: Double) {
        everRaw = everRaw ?? Range(low: raw, high: raw)
        everRaw?.add(raw)
    }

    /// Fit to judge a battery by: corrected, and seen to change. One stuck at a figure would pass for
    /// corrected until the car's voltage moved.
    public var isProven: Bool { isKnown && (everRaw?.width ?? 0) >= 0.3 }

    /// The adapter gives the same figure while the car's own voltage moves: its reading means nothing.
    public var isStuck: Bool {
        guard let rawSeen, let carSeen else { return false }
        return carSeen.width >= 0.5 && rawSeen.width < 0.15
    }

    public var isKnown: Bool { offset != nil && !isStuck }

    /// Nil when it isn't known how to correct it.
    public func corrected(_ raw: Double) -> Double? {
        guard isKnown, let offset else { return nil }
        return ((raw + offset) * 100).rounded() / 100
    }

    /// One reading of each, taken together. `car` is the 12 V battery's voltage as the car measures it.
    public mutating func learn(raw: Double, car: Double, at: Date) {
        observe(raw)
        rawSeen = rawSeen ?? Range(low: raw, high: raw)
        rawSeen?.add(raw)
        carSeen = carSeen ?? Range(low: car, high: car)
        carSeen?.add(car)
        if let last = pairs.last, at.timeIntervalSince(last.at) > 300 || at < last.at { pairs = [] }
        pairs.append(Pair(at: at, raw: raw, car: car))
        if pairs.count > Self.keep { pairs.removeFirst(pairs.count - Self.keep) }
        guard pairs.count >= Self.minimumPairs, let first = pairs.first, at.timeIntervalSince(first.at) >= Self.minimumSeconds else { return }
        let differences = pairs.map { $0.car - $0.raw }.sorted()
        let middle = differences[differences.count / 2]
        // The middle half must agree; a step in the load can put the odd pair out.
        guard differences[differences.count * 3 / 4] - differences[differences.count / 4] <= Self.agreement, abs(middle) <= Self.largestOffset else { return }
        offset = (middle * 100).rounded() / 100
        learnedAt = at
    }

    /// "Corrected by +1.0 V for this adapter".
    public var words: String {
        if isStuck { return "Not used: this adapter's reading doesn't move with the car's" }
        guard let offset else { return "Not checked against the car yet" }
        let text = abs(offset) < 0.05 ? "Checked against the car: accurate" : String(format: "Corrected by %+.1f V for this adapter", offset)
        return isProven ? text : text + ", but not yet seen to change with the car, so it isn't used to judge the battery"
    }
}
