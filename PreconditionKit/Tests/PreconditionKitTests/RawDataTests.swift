import Foundation
import XCTest
@testable import PreconditionKit

final class RawDataTests: XCTestCase {
    private let sensors = EGMPSensors.all

    private func iccuRecord(_ payload: [UInt8] = ICCUTests.recovered) -> RawRecord {
        var r = RawRecord(request: ICCU.ldc, status: .silent, at: t0, seconds: 0)
        r.answered([0x62, 0xE0, 0x11] + payload, at: t0, seconds: 0.083)
        return r
    }

    private func found(_ query: String, _ record: RawRecord? = nil) -> [OBDRequest] {
        RawData.requests(sensors: sensors, egmp: true).filter {
            RawData.matches(query, request: $0, record: $0 == record?.request ? record : nil, sensors: sensors)
        }
    }

    func testSearch() {
        let r = iccuRecord()
        for q in ["7E5", "7e5", "0x7E5", "E011", "22 E011", "ICCU", "12 V", "12 V system", "14.79", "81 %", "39 C6 04", "39c604"] {
            XCTAssertTrue(found(q, r).contains(ICCU.ldc), q)
        }
        XCTAssertEqual(found("7E5", r), [ICCU.ldc])
        XCTAssertEqual(found("ICCU", r), [ICCU.ldc])
        XCTAssertTrue(found("7E5").contains(ICCU.ldc), "found before it has answered")
        XCTAssertFalse(found("tyre", r).contains(ICCU.ldc))
        XCTAssertTrue(found("no such thing", r).isEmpty)
        XCTAssertEqual(found("").count, RawData.requests(sensors: sensors, egmp: true).count)
    }

    func testSensorSearchCoversGroupModuleAndDID() {
        func ids(_ q: String) -> Set<String> { Set(sensors.filter { RawData.matches(q, sensor: $0) }.map(\.id)) }
        XCTAssertTrue(ids("12 V system").isSuperset(of: ["obdVoltage", "aux12Amps", "ldcTemp"]))
        XCTAssertEqual(ids("7E5").count, 9)
        XCTAssertEqual(ids("e011"), ids("iccu / on"))
        XCTAssertTrue(ids("cabin").contains("cabin"))
        XCTAssertTrue(ids("climate control").contains("speed"), "by module")
    }

    func testByteTable() throws {
        let table = RawData.table(iccuRecord(ICCUTests.draining), sensors: sensors)
        XCTAssertEqual(table.count, 27)
        XCTAssertEqual(table[9].labels, ["ICCU converter temperature"])
        XCTAssertEqual(Set(table[18].labels), ["12 V battery current", "Car's 12 V load"])
        XCTAssertEqual(table[20].labels, ["12 V battery charge"])
        XCTAssertEqual(table[25].labels, [], "unknown stays unknown")
        XCTAssertEqual(table[20].value, 0x42)
        XCTAssertEqual(table[20].hex, "42")
        XCTAssertEqual(table[20].bits, "01000010")
        XCTAssertEqual(table[18].u16, 0x758B)
        XCTAssertEqual(table[3].s8, -8)
        XCTAssertEqual(table[0].s16, -1)
        XCTAssertNil(table[26].u16)
    }

    func testCellPagesAreLabelled() {
        var r = RawRecord(request: EGMP.cellBlocks[1].0, status: .silent, at: t0, seconds: 0)
        r.answered([0x62, 0x01, 0x03, 0xFF, 0xFF, 0xFF, 0xFF] + [UInt8](repeating: 0xC0, count: 32), at: t0, seconds: 0.1)
        let table = RawData.table(r, sensors: sensors)
        XCTAssertEqual(table[0].labels, ["Which cells are present"])
        XCTAssertEqual(table[4].labels, ["Cell 33"])
        XCTAssertEqual(table[35].labels, ["Cell 64"])
    }

    func testChangedBytesAndFailures() {
        var r = iccuRecord()
        XCTAssertTrue(r.changed.isEmpty, "nothing to compare the first with")
        var next = ICCUTests.recovered
        next[20] = 82
        r.answered([0x62, 0xE0, 0x11] + next, at: t0, seconds: 0.1)
        XCTAssertEqual(r.changed, [20])
        r.failed(.silent, at: t0.addingTimeInterval(5), seconds: 0.2)
        XCTAssertEqual(r.payload[20], 82, "the last answer stays")
        XCTAssertEqual(r.messageAt, t0)
        XCTAssertTrue(r.statusText.contains("No answer"))
        r.failed(.refused(0x31), at: t0, seconds: 0.1)
        XCTAssertEqual(r.statusText, "Refused: this car doesn't know that identifier (NRC 0x31)")
    }

    func testThePollerKeepsRawRepliesOnlyWhenAsked() async throws {
        var car = FakeOBDAdapter.Car()
        car.modules.remove(EGMPSensors.cluster)
        car.iccuDID = 0xE101
        let poller = LivePoller(elm: ELM327(transport: FakeOBDAdapter(car: car)), sensors: sensors)
        _ = try await poller.poll()
        var raw = await poller.raw
        XCTAssertTrue(raw.isEmpty)
        let extra = EGMP.cellBlocks.map(\.0)
        await poller.keepRaw(extra: extra)
        let sample = try await poller.poll()
        XCTAssertNotNil(sample.values["socBMS"])
        for _ in 0..<20 { _ = try await poller.poll() }
        raw = await poller.raw
        XCTAssertEqual(Set(raw.keys), Set(RawData.requests(sensors: sensors, egmp: true)))
        XCTAssertEqual(raw[ICCU.ldc]?.status, .refused(0x31))
        XCTAssertEqual(raw[EGMPSensors.clusterB002]?.status, .silent)
        XCTAssertEqual(raw[EGMP.bmsMain]?.message.prefix(3), [0x62, 0x01, 0x01])
        XCTAssertEqual(raw[extra[0]]?.status, .answered)
        await poller.keepRaw(extra: nil)
        raw = await poller.raw
        XCTAssertTrue(raw.isEmpty)
    }

    func testEveryKnownRequestIsARead() {
        for r in RawData.requests(sensors: EGMPSensors.sensors(iccu: ICCU.ldc2025) + GenericSensors.all, egmp: true) {
            XCTAssertTrue([0x22, 0x01].contains(r.service), RawData.title(r))
        }
    }

    func testExportMasksTheVIN() throws {
        var id = RawRecord(request: OBDRequest(header: 0x7E4, did: 0xF190), status: .silent, at: t0, seconds: 0)
        id.answered([0x62, 0xF1, 0x90] + Array("KNAC381AFN5012345".utf8), at: t0, seconds: 0.05)
        let json = String(decoding: RawData.json([iccuRecord(), id], sensors: sensors, car: "Kia EV6", vin: "KNAC381AFN5012345", at: t0), as: UTF8.self)
        let csv = RawData.csv([iccuRecord(), id], sensors: sensors)
        let serial = ISOTP.hex(Array("5012345".utf8))
        for text in [json, csv] {
            XCTAssertFalse(text.contains("KNAC381AFN5012345"))
            XCTAssertFalse(text.contains(serial))
            XCTAssertTrue(text.contains("39 C6 04 20"))
            XCTAssertTrue(text.contains("22E011"))
        }
        XCTAssertTrue(json.contains("KNA••••••••••2345"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual((object["replies"] as? [Any])?.count, 2)
        XCTAssertEqual(csv.split(separator: "\n").count, 3)
        XCTAssertTrue(csv.contains("12 V battery: 14.70 V"))
    }
}
