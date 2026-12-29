import Foundation
import XCTest
@testable import PreconditionKit

/// Real-car test, 29 December 2026: every module went silent while driving, with ATRV still answering.
final class RecoveryTests: XCTestCase {
    /// An adapter that restarts itself (a dip in its supply): echo on, headers off, its request header gone.
    /// ATRV still works, so it looks alive.
    func testAnAdapterThatResetItselfIsSetUpAgain() async throws {
        let adapter = FakeOBDAdapter()
        let elm = ELM327(transport: adapter)
        try await elm.initialise()
        _ = try await elm.read(ICCU.ldc)
        adapter.restart()
        let broken = try? await elm.read(ICCU.ldc)
        XCTAssertNil(broken, "the fault: silent until set up again")
        let volts = try await elm.readVoltage()
        XCTAssertEqual(volts, .volts(14.7))
        try await elm.reinitialise()
        let data = try await elm.read(ICCU.ldc)
        XCTAssertNotNil(ICCU.decode(data))
        XCTAssertFalse(adapter.commands.suffix(12).contains { $0.hasPrefix("3E") || $0.hasPrefix("01") }, "setting up asks the car nothing")
    }

    /// A reply that arrives after its command timed out must not answer the next command.
    func testALateReplyDoesntAnswerTheNextCommand() async throws {
        let late = LateTransport()
        let elm = ELM327(transport: late, pause: { _ in late.settle() })
        try await elm.initialise()
        late.delayNext()
        do {
            _ = try await elm.read(EGMP.bmsMain)
            XCTFail("expected a timeout")
        } catch { XCTAssertEqual(error as? OBDError, .timeout) }
        let volts = try await elm.readVoltage()
        XCTAssertEqual(volts, .volts(14.7))
        let data = try await elm.read(ICCU.ldc)
        XCTAssertNotNil(ICCU.decode(data))
    }

    /// A refusal, or one good reply in a slow round, is still an answer.
    func testRepliesCountDuringARound() async throws {
        let poller = LivePoller(elm: ELM327(transport: FakeOBDAdapter()), sensors: ICCU.sensors(ICCU.ldc2025), now: { t0 })
        _ = try? await poller.poll()
        let at = await poller.lastReplyAt
        XCTAssertEqual(at, t0, "it refused, so it's there")
    }

    func testAnswerWatch() {
        var w = AnswerWatch(startedAt: t0)
        XCTAssertEqual(w.state(at: t0.addingTimeInterval(3)), .waiting)
        w.answered(at: t0.addingTimeInterval(4))
        w.answered(at: t0.addingTimeInterval(2)) // an older one changes nothing
        XCTAssertEqual(w.state(at: t0.addingTimeInterval(8)), .answering)
        XCTAssertFalse(w.shouldRecover(at: t0.addingTimeInterval(8)))
        XCTAssertEqual(w.state(at: t0.addingTimeInterval(11)), .silent, "nothing for over 5 s isn't live")
        // Tries again, less and less often.
        var tries: [Double] = []
        for s in 5...200 where w.shouldRecover(at: t0.addingTimeInterval(Double(s))) {
            w.recovering(at: t0.addingTimeInterval(Double(s)))
            tries.append(Double(s))
        }
        XCTAssertEqual(tries.first, 10)
        XCTAssertGreaterThanOrEqual(tries.count, 4)
        XCTAssertGreaterThan(tries.last! - tries[tries.count - 2], tries[1] - tries[0])
        w.answered(at: t0.addingTimeInterval(201))
        XCTAssertEqual(w.state(at: t0.addingTimeInterval(202)), .answering)
        XCTAssertTrue(w.shouldRecover(at: t0.addingTimeInterval(208)), "starts quickly again next time")
    }
}

/// A car whose next reply can come after its command has timed out.
private final class LateTransport: OBDTransport, @unchecked Sendable {
    private let car = FakeOBDAdapter()
    private let state = Locked<(delay: Bool, late: [String])>((false, []))

    func delayNext() { state.withLock { $0.delay = true } }
    /// Time passes with nothing asked: whatever was on its way arrives and is dropped.
    func settle() { state.withLock { $0.late = [] } }

    func exchange(_ command: String) async throws -> String {
        let reply = try await car.exchange(command)
        let out: String? = state.withLock { s in
            if s.delay { s.delay = false; s.late.append(reply); return nil }
            guard !s.late.isEmpty else { return reply }
            s.late.append(reply)
            return s.late.removeFirst()
        }
        guard let out else { throw OBDError.timeout }
        return out
    }
}
