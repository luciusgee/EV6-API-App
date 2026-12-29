import Foundation
import XCTest
@testable import PreconditionKit

final class TroubleCodeTests: XCTestCase {
    private func diagnostics(_ scenario: DemoScenario, pauses: Locked<[Double]>? = nil, change: (inout FakeOBDAdapter.Car) -> Void = { _ in }) async throws -> (Diagnostics, FakeOBDAdapter) {
        var car = scenario.car(now: t0)
        change(&car)
        let adapter = FakeOBDAdapter(car: car)
        let elm = ELM327(transport: adapter)
        try await elm.initialise()
        return (Diagnostics(elm: elm, pause: { s in pauses?.withLock { $0.append(s) } }), adapter)
    }

    func testPermanentCodes() async throws {
        let (d, _) = try await diagnostics(.notCharging)
        let codes = try await d.emissionCodes()
        XCTAssertEqual(codes.filter { $0.source == .permanent }.map(\.code), ["P0C17", "U0594"])
        XCTAssertEqual(codes.filter { $0.source == .emission }.map(\.code), ["U0594"])
        XCTAssertEqual(Set(codes.map(\.id)).count, 3, "stored and permanent are listed apart")
        XCTAssertFalse(codes.contains { $0.source == .permanent && $0.isClearable })
        // Clearing leaves them.
        try await d.clearEmissionCodes()
        let left = try await d.emissionCodes()
        XCTAssertEqual(left.map(\.source), [.permanent, .permanent])
    }

    func testMeaningsAreNeverGuessed() {
        func meaning(_ code: String, _ failure: UInt8 = 0) -> String? { TroubleCode(code: code, failureType: failure, ecuHeader: 0x7E5).meaning }
        XCTAssertEqual(meaning("P0C17"), "Drive motor A position sensor, calibration not learned")
        XCTAssertEqual(meaning("U0594"), "Invalid data received from hybrid/EV powertrain control module")
        XCTAssertEqual(meaning("P1A90", 0x96), "DC/DC converter input voltage sensor fault")
        XCTAssertNil(meaning("P1A90"), "only known with its failure type")
        XCTAssertNil(meaning("P0D94", 0x92))
        XCTAssertFalse(TroubleCode.unknownMeaning.lowercased().contains("manufacturer"))
    }

    func testActiveOrStored() {
        func text(_ status: UInt8, _ source: TroubleCode.Source = .module) -> String { TroubleCode(code: "P0D94", status: status, ecuHeader: 0x7E6, source: source).activityText }
        XCTAssertEqual(text(0x09), "Active now")
        XCTAssertEqual(text(0x08), "Stored, not active now")
        XCTAssertTrue(text(0x04).hasPrefix("Pending"))
        XCTAssertTrue(text(0x08, .permanent).hasPrefix("Permanent"))
        XCTAssertTrue(text(0x08, .emission).contains("doesn't say"))
    }

    func testScanAsksBrakesAndSteeringGently() async throws {
        let pauses = Locked<[Double]>([])
        let (d, adapter) = try await diagnostics(.notCharging, pauses: pauses)
        let found = try await d.scanCodes()
        XCTAssertEqual(pauses.current.count, 4, "before and after each of two modules")
        XCTAssertEqual(found.first { $0.ecu.header == 0x7E5 }?.codes.map(\.displayCode), ["P1A90-96"])
        XCTAssertEqual(found.first { $0.ecu.header == 0x744 }?.codes.map(\.displayCode), ["P0D94-92"])
        XCTAssertNil(found.first { $0.ecu.header == 0x7B7 }, "not fitted")
        // Reads only.
        for c in adapter.commands where !c.hasPrefix("AT") { XCTAssertTrue(c.hasPrefix("19"), c) }
    }

    func testQuickScanTouchesOnlyTheChargingModules() async throws {
        let (d, adapter) = try await diagnostics(.notCharging)
        let found = try await d.scanCodes(Diagnostics.twelveVoltModules)
        let codes = found.flatMap(\.codes)
        XCTAssertEqual(found.count, 4)
        XCTAssertEqual(codes.map(\.displayCode), ["P1A90-96", "P0D94-92"])
        XCTAssertTrue(codes[0].isICCURecallCode)
        XCTAssertEqual(adapter.commands.filter { $0.hasPrefix("ATSH") }, ["ATSH7E5", "ATSH744", "ATSH7E4", "ATSH7E2"])
    }

    func testAnAsleepCarThrowsRatherThanSayingNoCodes() async throws {
        let (d, _) = try await diagnostics(.asleepFlat)
        do {
            _ = try await d.scanCodes()
            XCTFail("expected an error")
        } catch { XCTAssertEqual(error as? OBDError, .noData) }
    }

    func testABusErrorIsSilenceNotAnAnswer() async throws {
        struct Dead: OBDTransport {
            func exchange(_ command: String) async throws -> String { command.hasPrefix("AT") ? "OK\r>" : "CAN ERROR\r>" }
        }
        do {
            _ = try await Diagnostics(elm: ELM327(transport: Dead()), pause: { _ in }).scanCodes()
            XCTFail("expected an error")
        } catch { XCTAssertEqual(error as? OBDError, .noData) }
    }

    func testASilentModuleIsMissingFromAScanNotClean() async throws {
        let (d, _) = try await diagnostics(.notCharging) { $0.modules.remove(0x7E5) }
        let found = try await d.scanCodes(Diagnostics.twelveVoltModules)
        XCTAssertEqual(found.map(\.ecu.header), [0x744, 0x7E4, 0x7E2])
    }

    func testReport() {
        let text = TroubleCode.report([
            TroubleCode(code: "P0D94", failureType: 0x92, ecuHeader: 0x7E6),
            TroubleCode(code: "P0C17", ecuHeader: 0x7E0, source: .permanent),
        ], asked: "every module", missed: [ECU.named(0x7D2).name], car: "Kia EV6", vin: "KNAC381AFN5012345", at: t0, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(text.contains("P0D94-92  Meaning unknown: ask a dealer to look it up\n    Stored, not active now"))
        XCTAssertTrue(text.contains("Permanent codes (OBD-II)\n  P0C17"))
        XCTAssertTrue(text.contains("KNA••••••••••2345"))
        XCTAssertFalse(text.contains("KNAC381AFN5012345"))
        XCTAssertTrue(text.contains("23 September 2026, 15:00"))
        XCTAssertTrue(text.contains("Couldn't be read: Airbags"))
        XCTAssertTrue(text.contains("Asked: every module"))
    }

    func testOldSavedCodesStillDecode() throws {
        let old = #"{"code":"P0AA6","failureType":0,"status":8,"ecuHeader":2020,"raw":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(TroubleCode.self, from: Data(old.utf8)).source, .module)
    }
}
