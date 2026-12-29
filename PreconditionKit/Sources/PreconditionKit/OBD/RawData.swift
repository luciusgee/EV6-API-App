import Foundation

/// The latest raw reply to one request the app knows.
public struct RawRecord: Equatable, Sendable, Identifiable {
    public enum Status: Equatable, Sendable {
        case answered
        /// UDS negative response code.
        case refused(UInt8)
        case silent
        case failed(String)
    }

    public var request: OBDRequest
    public var status: Status
    /// The last attempt, and how long it took.
    public var at: Date
    public var seconds: Double
    /// The last whole answer, with its response byte and echoed identifier, and when it came. Kept when a
    /// later attempt fails, with `status` saying so.
    public var message: [UInt8] = []
    public var messageAt: Date?
    /// Payload offsets that differ from the answer before.
    public var changed: Set<Int> = []

    public var id: OBDRequest { request }

    public init(request: OBDRequest, status: Status, at: Date, seconds: Double) {
        self.request = request
        self.status = status
        self.at = at
        self.seconds = seconds
    }

    /// What the sensors decode: the message without its response byte and echo.
    public var payload: [UInt8] { Array(message.dropFirst(1 + request.echo)) }

    public mutating func answered(_ new: [UInt8], at: Date, seconds: Double) {
        let old = payload
        let first = message.isEmpty
        status = .answered
        self.at = at
        self.seconds = seconds
        message = new
        messageAt = at
        let now = payload
        changed = first ? [] : Set((0..<max(old.count, now.count)).filter { i in
            (i < old.count ? old[i] : nil) != (i < now.count ? now[i] : nil)
        })
    }

    public mutating func failed(_ status: Status, at: Date, seconds: Double) {
        self.status = status
        self.at = at
        self.seconds = seconds
        changed = []
    }

    /// In plain English.
    public var statusText: String {
        switch status {
        case .answered: return "Answered"
        case .refused(let code): return "Refused: \(Self.refusal(code))"
        case .silent: return "No answer: the module may be asleep or not fitted"
        case .failed(let why): return "Failed: \(why)"
        }
    }

    static func refusal(_ code: UInt8) -> String {
        let words: String
        switch code {
        case 0x10: words = "no reason given"
        case 0x11, 0x7F: words = "this module doesn't offer that kind of request right now"
        case 0x12, 0x7E: words = "this module doesn't offer that request"
        case 0x13: words = "the request was the wrong length"
        case 0x21: words = "the module is busy"
        case 0x22: words = "not in the car's current state"
        case 0x31: words = "this car doesn't know that identifier"
        case 0x33: words = "it's locked to the maker's own tools"
        default: words = "unknown reason"
        }
        return words + String(format: " (NRC 0x%02X)", code)
    }
}

/// One payload byte, read every way.
public struct RawByte: Equatable, Sendable, Identifiable {
    public var offset: Int
    public var value: UInt8
    /// With the byte after it; nil for the last.
    public var u16: Int?
    /// The sensors that read this byte.
    public var labels: [String]

    public var id: Int { offset }
    public var hex: String { String(format: "%02X", value) }
    public var s8: Int { Int(Int8(bitPattern: value)) }
    public var s16: Int? { u16.map { Int(Int16(truncatingIfNeeded: $0)) } }
    public var bits: String {
        let b = String(value, radix: 2)
        return String(repeating: "0", count: 8 - b.count) + b
    }
}

extension Sensor {
    /// The payload bytes this sensor reads, found by changing each bit in turn and seeing whether the
    /// value moves.
    public func bytesUsed(in payload: [UInt8]) -> Set<Int> {
        let base = value(from: payload)
        var out = Set<Int>()
        var d = payload
        for i in d.indices {
            for bit in 0..<8 {
                d[i] = payload[i] ^ (1 << UInt8(bit))
                if value(from: d) != base { out.insert(i); break }
            }
            d[i] = payload[i]
        }
        return out
    }
}

/// Listing, searching and exporting raw replies.
public enum RawData {
    /// Every request the app knows for these sensors, plus the cell-voltage pages on E-GMP cars. Only ever
    /// known requests, all of them reads.
    public static func requests(sensors: [Sensor], egmp: Bool) -> [OBDRequest] {
        var out = LivePoller.requests(for: sensors)
        if egmp { out += EGMP.cellBlocks.map(\.0).filter { !out.contains($0) } }
        return out
    }

    public static func moduleName(_ request: OBDRequest) -> String {
        request.header == OBDRequest.broadcast ? "Standard OBD-II (all modules)" : ECU.named(request.header).name
    }

    /// "7E5  22 E011".
    public static func title(_ request: OBDRequest) -> String {
        String(format: "%03X  %02X ", request.header, request.service) + request.parameter.map { String(format: "%02X", $0) }.joined()
    }

    public static func table(_ record: RawRecord, sensors: [Sensor]) -> [RawByte] {
        let payload = record.payload
        var labels: [Int: [String]] = [:]
        for s in sensors where s.request == record.request {
            for i in s.bytesUsed(in: payload) { labels[i, default: []].append(s.name) }
        }
        if let block = EGMP.cellBlocks.first(where: { $0.0 == record.request }) {
            for i in payload.indices.prefix(36) { labels[i, default: []].append(i < 4 ? "Which cells are present" : "Cell \(block.1 + i - 3)") }
        }
        return payload.indices.map { i in
            RawByte(offset: i, value: payload[i], u16: i + 1 < payload.count ? Int(payload[i]) << 8 | Int(payload[i + 1]) : nil, labels: labels[i] ?? [])
        }
    }

    /// Matches module name, header, identifier, sensor names, groups and values, and the reply's bytes with
    /// or without spaces.
    public static func matches(_ query: String, request: OBDRequest, record: RawRecord?, sensors: [Sensor]) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        let mine = sensors.filter { $0.request == request }
        var fields = [moduleName(request), title(request), request.command] + mine.flatMap { [$0.name, $0.group.rawValue] }
        if let record, !record.message.isEmpty {
            let payload = record.payload
            fields += mine.compactMap { s in s.value(from: payload).map(s.format) }
        }
        if fields.contains(where: { $0.lowercased().contains(q) }) { return true }
        // "0x7E5", "22 E0 11", "5E592".
        var hex = q.replacingOccurrences(of: " ", with: "")
        if hex.hasPrefix("0x") { hex.removeFirst(2) }
        guard hex.count >= 2, hex.allSatisfy(\.isHexDigit) else { return false }
        if String(format: "%03x", request.header) == hex || request.command.lowercased().contains(hex) { return true }
        guard let record, hex.count >= 2 else { return false }
        return ISOTP.hex(record.message).replacingOccurrences(of: " ", with: "").lowercased().contains(hex)
    }

    /// Whether a sensor belongs in a search of the sensor list: its name, group, module or identifier.
    public static func matches(_ query: String, sensor: Sensor) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        let r = sensor.request
        let fields = [sensor.name, sensor.group.rawValue, moduleName(r), title(r), r.command, String(format: "0x%03X", r.header)]
        return fields.contains { $0.lowercased().contains(q) }
            || fields.contains { $0.lowercased().replacingOccurrences(of: " ", with: "").contains(q.replacingOccurrences(of: " ", with: "")) && q.count > 3 }
    }

    // MARK: Export

    /// The message with the serial part of any VIN in it starred out.
    static func maskingVIN(_ message: [UInt8]) -> [UInt8] {
        var out = message
        guard message.count >= 17 else { return out }
        for start in 0...(message.count - 17) {
            let run = message[start..<(start + 17)]
            guard run.allSatisfy({ (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) }),
                  VIN(String(decoding: run, as: UTF8.self)) != nil else { continue }
            for i in (start + 3)..<(start + 13) { out[i] = 0x2A }
        }
        return out
    }

    private struct Export: Encodable {
        struct Entry: Encodable {
            var module: String
            var header: String
            var request: String
            var status: String
            var askedAt: Date
            var milliseconds: Int
            var answeredAt: Date?
            var reply: String
            var values: [String: Double]
        }

        var exportedAt: Date
        var car: String
        var vin: String?
        var note: String
        var replies: [Entry]
        var adapterLog: [ELM327.Exchange]
    }

    public static func json(_ records: [RawRecord], sensors: [Sensor], car: String, vin: String?, at: Date, log: [ELM327.Exchange] = []) -> Data {
        let entries = records.map { r in
            Export.Entry(
                module: moduleName(r.request), header: String(format: "0x%03X", r.request.header), request: r.request.command, status: r.statusText,
                askedAt: r.at, milliseconds: Int((r.seconds * 1000).rounded()), answeredAt: r.messageAt,
                reply: ISOTP.hex(maskingVIN(r.message)), values: values(r, sensors)
            )
        }
        let export = Export(
            exportedAt: at, car: car, vin: vin.map(VIN.masked),
            note: "Replies are whole: response byte, echoed identifier, then data. Byte offsets in the app count from the data. adapterLog is every recent command and its reply, oldest first.", replies: entries, adapterLog: log
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(export)) ?? Data()
    }

    public static func csv(_ records: [RawRecord], sensors: [Sensor]) -> String {
        let iso = ISO8601DateFormatter()
        func quoted(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var out = "module,header,request,status,asked_at,ms,answered_at,reply,values\n"
        for r in records {
            let mine = sensors.filter { $0.request == r.request }
            let payload = r.payload
            let decoded = r.message.isEmpty ? [] : mine.compactMap { s in s.value(from: payload).map { "\(s.name): \(s.format($0))" } }
            out += [
                quoted(moduleName(r.request)), String(format: "0x%03X", r.request.header), r.request.command, quoted(r.statusText),
                iso.string(from: r.at), String(Int((r.seconds * 1000).rounded())), r.messageAt.map(iso.string) ?? "",
                quoted(ISOTP.hex(maskingVIN(r.message))), quoted(decoded.joined(separator: "; ")),
            ].joined(separator: ",") + "\n"
        }
        return out
    }

    private static func values(_ r: RawRecord, _ sensors: [Sensor]) -> [String: Double] {
        r.message.isEmpty ? [:] : Sensor.decode(sensors, request: r.request, data: r.payload)
    }
}
