import Foundation

/// The integrated charging control unit (0x7E5) of an E-GMP car: its DC-DC converter (LDC), which charges
/// the 12 V battery from the main one, and the 12 V battery's own sensor.
///
/// Layout worked out independently by psugarev/ev-info and OBDb/Kia-EV6; offsets count from the first byte
/// after `62 DID DID`, as in `EGMP`. Every value is range-checked: an impossible one (all-FF bytes, a
/// charge over 100 %) is left out rather than shown.
public enum ICCU {
    public static let header: UInt16 = 0x7E5
    /// 2021–24 cars.
    public static let ldc = OBDRequest(header: header, did: 0xE011)
    /// 2025-on cars, with the same layout.
    public static let ldc2025 = OBDRequest(header: header, did: 0xE101)

    public static let ldcVoltsRange = 6.0...18.0
    public static let batteryVoltsRange = 6.0...18.0

    public struct Reading: Equatable, Sendable {
        public var ldcTempC: Double?
        /// What the converter puts out to the 12 V side. Sits at the battery's own voltage when it's off.
        public var ldcVolts: Double?
        public var ldcAmps: Double?
        /// From the main battery: hundreds of volts with the high-voltage relay closed, near zero without.
        public var ldcInputVolts: Double?
        /// Positive while charging the 12 V battery, negative while it drains.
        public var batteryAmps: Double?
        public var batterySocPercent: Double?
        public var batteryVolts: Double?
        public var batteryTempC: Double?

        /// What the rest of the car draws from the 12 V side: converter output less what goes into the
        /// battery.
        public var carLoadAmps: Double? {
            guard let ldcAmps, let batteryAmps else { return nil }
            return ldcAmps - batteryAmps
        }

        public init() {}

        var isEmpty: Bool { self == Reading() }
    }

    /// Nil for a short or all-FF answer.
    public static func decode(_ d: [UInt8]) -> Reading? {
        guard d.count >= 25, !d[9...24].allSatisfy({ $0 == 0xFF }) else { return nil }
        func u16(_ i: Int) -> Double? {
            guard !(d[i] == 0xFF && d[i + 1] == 0xFF) else { return nil }
            return Double(Int(d[i]) << 8 | Int(d[i + 1]))
        }
        func within(_ v: Double?, _ range: ClosedRange<Double>) -> Double? {
            v.flatMap { range.contains($0) ? $0 : nil }
        }
        var r = Reading()
        r.ldcTempC = d[9] == 0xFF ? nil : within(Double(d[9]) - 100, -60...140)
        r.ldcVolts = within(u16(10).map { $0 / 1000 }, ldcVoltsRange)
        r.ldcAmps = within(u16(12).map { $0 / 100 }, 0...300)
        r.ldcInputVolts = within(u16(14).map { $0 / 10 }, 0...1000)
        r.batteryAmps = within(u16(18).map { $0 / 100 - 327 }, -300...300)
        r.batterySocPercent = within(Double(d[20]), 0...100)
        r.batteryVolts = within(u16(21).map { $0 / 1000 + 6 }, batteryVoltsRange)
        r.batteryTempC = within(u16(23).map { $0 / 2 - 40 }, -40...90)
        return r.isEmpty ? nil : r
    }

    /// The 12 V sensors read from this request.
    public static func sensors(_ request: OBDRequest) -> [Sensor] {
        func field(_ path: KeyPath<Reading, Double?> & Sendable) -> @Sendable ([UInt8]) -> Double? {
            { decode($0)?[keyPath: path] }
        }
        return [
            Sensor("aux12Volts", "12 V battery", .twelveVolt, unit: "V", request: request, range: 10...15.5, decimals: 2, decode: field(\.batteryVolts)),
            Sensor("aux12Amps", "12 V battery current", .twelveVolt, unit: "A", request: request, range: -100...100, decimals: 1, decode: field(\.batteryAmps)),
            Sensor("aux12Soc", "12 V battery charge", .twelveVolt, unit: "%", request: request, range: 0...100, decode: field(\.batterySocPercent)),
            Sensor("aux12Temp", "12 V battery temperature", .twelveVolt, unit: "°C", request: request, range: -20...60, decode: field(\.batteryTempC)),
            Sensor("ldcVolts", "ICCU 12 V output", .twelveVolt, unit: "V", request: request, range: 10...15.5, decimals: 2, decode: field(\.ldcVolts)),
            Sensor("ldcAmps", "ICCU 12 V output current", .twelveVolt, unit: "A", request: request, range: 0...150, decimals: 1, decode: field(\.ldcAmps)),
            Sensor("ldcInputVolts", "ICCU input from main battery", .twelveVolt, unit: "V", request: request, range: 0...850, decimals: 1, decode: field(\.ldcInputVolts)),
            Sensor("ldcTemp", "ICCU converter temperature", .twelveVolt, unit: "°C", request: request, range: -20...100, decode: field(\.ldcTempC)),
            Sensor("carLoad12", "Car's 12 V load", .twelveVolt, unit: "A", request: request, range: 0...150, decimals: 1, decode: field(\.carLoadAmps)),
        ]
    }

    /// What the ICCU said to a first request.
    public enum Availability: Equatable, Sendable {
        /// It answers on this request.
        case available(OBDRequest)
        /// Neither request is known to this car (some 2025-on cars).
        case unsupported
        /// No answer: the car is probably asleep. Not a fault.
        case asleep
    }

    /// Asks for `known` first when this car's request is remembered, otherwise E011. The other one only
    /// when that's refused as unknown (NRC 0x31).
    public static func probe(_ elm: ELM327, known: OBDRequest? = nil) async -> Availability {
        let order: [OBDRequest] = [known].compactMap { $0 } + [ldc, ldc2025].filter { $0 != known }
        for request in order {
            do {
                _ = try await elm.read(request)
                return .available(request)
            } catch OBDError.rejected(0x31) {
                continue
            } catch {
                return .asleep
            }
        }
        return .unsupported
    }
}
