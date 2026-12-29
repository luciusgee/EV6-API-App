import Foundation
import XCTest
@testable import PreconditionKit

final class ICCUTests: XCTestCase {
    static let charging = try! ISOTP.bytes("FF FF FF F8 01 01 00 00 00 73 3A 5F 0A A9 1B 19 39 26 84 5E 59 21 FC 00 68 08 01")
    static let draining = try! ISOTP.bytes("FF FF FF F8 01 00 00 00 00 77 2E 59 00 00 00 47 2D 2B 75 8B 42 17 04 00 74 08 01")
    static let recovered = try! ISOTP.bytes("FF FF FF F8 01 01 00 00 00 78 39 C6 04 20 1E 77 39 26 80 DC 51 21 FC 00 64 08 01")

    private func check(
        _ bytes: [UInt8], ldcTemp: Double, ldcV: Double, ldcA: Double, input: Double,
        amps: Double, soc: Double, volts: Double, temp: Double, line: UInt = #line
    ) throws {
        let r = try XCTUnwrap(ICCU.decode(bytes), line: line)
        XCTAssertEqual(r.ldcTempC ?? .nan, ldcTemp, accuracy: 0.001, line: line)
        XCTAssertEqual(r.ldcVolts ?? .nan, ldcV, accuracy: 0.0001, line: line)
        XCTAssertEqual(r.ldcAmps ?? .nan, ldcA, accuracy: 0.001, line: line)
        XCTAssertEqual(r.ldcInputVolts ?? .nan, input, accuracy: 0.01, line: line)
        XCTAssertEqual(r.batteryAmps ?? .nan, amps, accuracy: 0.001, line: line)
        XCTAssertEqual(r.batterySocPercent, soc, line: line)
        XCTAssertEqual(r.batteryVolts ?? .nan, volts, accuracy: 0.0001, line: line)
        XCTAssertEqual(r.batteryTempC ?? .nan, temp, accuracy: 0.001, line: line)
        XCTAssertEqual(r.carLoadAmps ?? .nan, ldcA - amps, accuracy: 0.001, line: line)
    }

    /// A real capture (ev-info).
    func testCharging() throws {
        try check(Self.charging, ldcTemp: 15, ldcV: 14.943, ldcA: 27.29, input: 693.7, amps: 11.86, soc: 89, volts: 14.70, temp: 12)
    }

    /// A real EV6 capture (OBDb).
    func testNotChargingAndDraining() throws {
        try check(Self.draining, ldcTemp: 19, ldcV: 11.865, ldcA: 0, input: 7.1, amps: -26.09, soc: 66, volts: 11.892, temp: 18)
    }

    /// Built to match readings seen on a car, not a capture.
    func testRecovered() throws {
        try check(Self.recovered, ldcTemp: 20, ldcV: 14.79, ldcA: 10.56, input: 779.9, amps: 2.88, soc: 81, volts: 14.70, temp: 10)
    }

    func testShortAndEmptyReplies() {
        XCTAssertNil(ICCU.decode([]))
        XCTAssertNil(ICCU.decode(Array(Self.charging.prefix(24))))
        XCTAssertNotNil(ICCU.decode(Array(Self.charging.prefix(25))))
        XCTAssertNil(ICCU.decode([UInt8](repeating: 0xFF, count: 27)))
    }

    func testImpossibleValuesAreLeftOut() throws {
        var d = Self.charging
        d[20] = 101
        XCTAssertNil(ICCU.decode(d)?.batterySocPercent)
        XCTAssertNotNil(ICCU.decode(d)?.batteryVolts, "one bad value doesn't lose the others")
        d[21] = 0x2E; d[22] = 0xE1 // 12.001 + 6 = 18.001 V
        XCTAssertNil(ICCU.decode(d)?.batteryVolts)
        d[10] = 0; d[11] = 0
        XCTAssertNil(ICCU.decode(d)?.ldcVolts, "0 V isn't shown as a reading")
        d[12] = 0xFF; d[13] = 0xFF
        let r = try XCTUnwrap(ICCU.decode(d))
        XCTAssertNil(r.ldcAmps)
        XCTAssertNil(r.carLoadAmps, "no load without both currents")
    }

    func testSensorsUseTheSameDecoder() throws {
        let sensors = ICCU.sensors(ICCU.ldc)
        let v = Sensor.decode(sensors, request: ICCU.ldc, data: Self.draining)
        XCTAssertEqual(v.count, 9)
        XCTAssertEqual(v["aux12Amps"] ?? 0, -26.09, accuracy: 0.001)
        XCTAssertEqual(v["carLoad12"] ?? 0, 26.09, accuracy: 0.001)
        XCTAssertTrue(Sensor.decode(sensors, request: ICCU.ldc, data: [1, 2, 3]).isEmpty)
    }

    func testBMSVoltage() {
        var d = [UInt8](repeating: 0, count: 59)
        XCTAssertNil(EGMPSensors.bms12Volts.value(from: d), "0 is missing, not 0 V")
        d[29] = 147
        XCTAssertEqual(EGMPSensors.bms12Volts.value(from: d) ?? 0, 14.7, accuracy: 0.001)
        d[29] = 0xFF
        XCTAssertNil(EGMPSensors.bms12Volts.value(from: d))
        XCTAssertNil(EGMPSensors.bms12Volts.value(from: Array(d.prefix(20))))
    }

    func testTheTwelveVoltGroup() {
        let ids = Set(EGMPSensors.all.filter { $0.group == .twelveVolt }.map(\.id))
        XCTAssertEqual(ids.count, 11)
        XCTAssertTrue(ids.isSuperset(of: ["obdVoltage", "bms12Volts", "aux12Volts", "carLoad12"]))
        XCTAssertEqual(GenericSensors.sensor("obdVoltage")?.group, .twelveVolt)
        XCTAssertEqual(EGMPSensors.sensors(iccu: ICCU.ldc2025).first { $0.id == "aux12Volts" }?.request.command, "22E101")
        XCTAssertNil(EGMPSensors.sensors(iccu: nil).first { $0.id == "aux12Volts" })
        XCTAssertEqual(Set(EGMPSensors.all.map(\.id)).count, EGMPSensors.all.count, "ids are unique")
        XCTAssertEqual(ECU.named(0x7E5).name, "ICCU / on-board charger")
    }

    // MARK: Which request

    private func probe(_ change: (inout FakeOBDAdapter.Car) -> Void, known: OBDRequest? = nil) async -> (ICCU.Availability, [String]) {
        var car = FakeOBDAdapter.Car()
        change(&car)
        let adapter = FakeOBDAdapter(car: car)
        let elm = ELM327(transport: adapter)
        try? await elm.initialise()
        let result = await ICCU.probe(elm, known: known)
        return (result, adapter.commands.filter { $0.hasPrefix("22") })
    }

    func testProbeTriesE101OnlyAfterARefusal() async {
        var (result, asked) = await probe { _ in }
        XCTAssertEqual(result, .available(ICCU.ldc))
        XCTAssertEqual(asked, ["22E011"])
        (result, asked) = await probe { $0.iccuDID = 0xE101 }
        XCTAssertEqual(result, .available(ICCU.ldc2025))
        XCTAssertEqual(asked, ["22E011", "22E101"])
        (result, asked) = await probe({ $0.iccuDID = 0xE101 }, known: ICCU.ldc2025)
        XCTAssertEqual(asked, ["22E101"], "remembered")
        (result, asked) = await probe { $0.iccuDID = nil }
        XCTAssertEqual(result, .unsupported)
        XCTAssertEqual(asked, ["22E011", "22E101"])
    }

    func testSilenceIsAsleepNotUnsupported() async {
        var (result, asked) = await probe { $0.asleep = true }
        XCTAssertEqual(result, .asleep)
        XCTAssertEqual(asked, ["22E011"], "silence never leads to E101")
        (result, asked) = await probe { $0.modules.remove(0x7E5) }
        XCTAssertEqual(result, .asleep)
    }
}
