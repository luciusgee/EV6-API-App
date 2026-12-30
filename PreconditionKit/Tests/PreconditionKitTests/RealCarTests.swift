import Foundation
import XCTest
@testable import PreconditionKit

/// Problems found on a real 2022 EV6 on 29 December 2026, with replies captured from 2022 EV6s (OBDb).
final class RealCarTests: XCTestCase {
    // 22 0101, after 62 01 01.
    static let driving = try! ISOTP.bytes("ef fb e7 ef 75 00 00 00 00 00 ff 68 1c 2c 01 ff 00 01 00 01 00 00 22 bb 9d bb 71 00 00 90 00 01 fa 80 00 01 f0 20 00 01 79 d3 00 01 6b 2c 01 96 be ca 00 02 d1 0e 18 00 00 06 72")
    static let off = try! ISOTP.bytes("ef fb e7 ef 7c 00 00 00 00 00 00 00 1c 6e 13 10 12 10 12 10 12 00 3d bd 0d bd 27 00 00 7c 00 01 fa 03 00 01 f2 ef 00 01 7b 3f 00 01 6d c0 01 67 30 16 00 00 8b 00 00 00 00 0b b8")
    static let charging = try! ISOTP.bytes("ef fb e7 ef 84 20 40 01 72 00 ff a3 1d 43 08 06 06 08 06 07 06 00 2d c3 36 c2 23 00 00 7f 00 01 b7 c4 00 01 b7 18 00 01 49 ff 00 01 3f c1 01 38 ef bc 00 02 ec 00 00 00 00 06 a3")
    // 22 E004 in D at 58 km/h, and 22 BC03 with the ignition on and off.
    static let inD = try! ISOTP.bytes("fc 00 00 00 00 0a f6 04 7d 19 92 0e 71 6d 05 00 00 00")
    static let ignitionOn = try! ISOTP.bytes("fd ee 20 63 00 66 04 00")
    static let ignitionOff = try! ISOTP.bytes("fd ee 20 63 0a 06 04 00")

    private func values(_ replies: [(OBDRequest, [UInt8])]) -> [String: Double] {
        replies.reduce(into: [:]) { $0.merge(Sensor.decode(EGMPSensors.all, request: $1.0, data: $1.1)) { $1 } }
    }

    // MARK: 1. READY

    func testRealRepliesGiveTheRightState() {
        let bms = EGMP.bmsMain, vcu = EGMPSensors.vcuE004, gateway = EGMPSensors.igpmBC03
        XCTAssertEqual(CarPower(values: values([(bms, Self.driving), (vcu, Self.inD), (gateway, Self.ignitionOn)])), .ready)
        XCTAssertEqual(CarPower(values: values([(bms, Self.driving)])), .ready, "the motor's turning")
        XCTAssertEqual(CarPower(values: values([(vcu, Self.inD)])), .ready, "with the battery module silent")
        XCTAssertEqual(CarPower(values: values([(bms, Self.off), (gateway, Self.ignitionOff)])), .awake)
        XCTAssertEqual(CarPower(values: values([(bms, Self.off), (gateway, Self.ignitionOn)])), .on)
        XCTAssertEqual(CarPower(values: values([(bms, Self.charging), (gateway, Self.ignitionOff)])), .charging)
        // Why it went wrong: the flags used before are 0 even while driving.
        XCTAssertEqual(Self.driving[9], 0)
        XCTAssertEqual(Self.driving[50], 0)
    }

    func testRealValues() {
        let v = values([(EGMP.bmsMain, Self.driving), (EGMPSensors.vcuE004, Self.inD)])
        XCTAssertEqual(v["bms12Volts"] ?? 0, 14.4, accuracy: 0.01)
        XCTAssertEqual(v["inverterVolts"], 721)
        XCTAssertEqual(v["rpmFront"], 3608)
        XCTAssertEqual(v["vcuSpeed"] ?? 0, 58.3, accuracy: 0.1)
        XCTAssertEqual(v["vcu12Volts"] ?? 0, 13.68, accuracy: 0.01)
        XCTAssertEqual(v["charger"], 0)
        XCTAssertEqual(values([(EGMP.bmsMain, Self.charging)])["charger"], 1)
    }

    private func charging(_ at: Date, _ power: CarPower) -> TwelveVoltSample {
        var r = ICCU.Reading()
        r.ldcVolts = 14.4; r.ldcAmps = 16; r.ldcInputVolts = 722; r.batteryAmps = 2.4; r.batteryVolts = 14.3; r.batterySocPercent = 86
        return TwelveVoltSample(at: at, power: power, iccu: r)
    }

    func testClearChargingIsSaidWhateverTheState() {
        for state in [CarPower.unknown, .on, .toppingUp, .ready, .charging] {
            let a = TwelveVoltAnalysis(samples: (0...20).map { charging(t0.addingTimeInterval(Double($0) - 20), state) }, now: t0, codes: [])
            XCTAssertEqual(a.verdict, .chargingNormally, "\(state)")
            XCTAssertEqual(a.notChecked.contains { $0.hasPrefix("READY") }, ![.ready, .charging].contains(state), "\(state)")
        }
        // The state changing its mind doesn't restart the watch.
        let mixed = (0...20).map { charging(t0.addingTimeInterval(Double($0) - 20), $0 % 2 == 0 ? .on : .unknown) }
        XCTAssertEqual(TwelveVoltAnalysis(samples: mixed, now: t0, codes: []).verdict, .chargingNormally)
    }

    // MARK: 2. The adapter's own voltage

    func testLearnsHowFarOutTheAdapterIs() {
        var c = PortCalibration()
        XCTAssertNil(c.corrected(13.3))
        for i in 0...25 { c.learn(raw: 13.3, car: i % 5 == 0 ? 14.4 : 14.3, at: t0.addingTimeInterval(Double(i))) }
        XCTAssertEqual(c.offset ?? 0, 1.0, accuracy: 0.05)
        XCTAssertEqual(c.corrected(11.3) ?? 0, 12.3, accuracy: 0.05)
        XCTAssertTrue(c.words.contains("+1.0 V"))
        XCTAssertEqual(try JSONDecoder().decode(PortCalibration.self, from: JSONEncoder().encode(c)), c)
    }

    func testDoesntLearnFromTooLittleOrNonsense() {
        var few = PortCalibration()
        for i in 0..<7 { few.learn(raw: 13.3, car: 14.3, at: t0.addingTimeInterval(Double(i * 4))) }
        XCTAssertNil(few.offset)
        var wild = PortCalibration()
        for i in 0...30 { wild.learn(raw: 13.3, car: i % 2 == 0 ? 12.5 : 14.3, at: t0.addingTimeInterval(Double(i))) }
        XCTAssertNil(wild.offset)
        var far = PortCalibration()
        for i in 0...30 { far.learn(raw: 9, car: 14.3, at: t0.addingTimeInterval(Double(i))) }
        XCTAssertNil(far.offset)
    }

    /// The same figure whatever the car's voltage does: stale, not low.
    func testAStuckReadingIsNotUsed() {
        var c = PortCalibration()
        for i in 0...30 { c.learn(raw: 13.3, car: 14.3, at: t0.addingTimeInterval(Double(i))) }
        XCTAssertNotNil(c.corrected(13.3))
        for i in 0...30 { c.learn(raw: 13.3, car: 12.6, at: t0.addingTimeInterval(Double(600 + i))) }
        XCTAssertTrue(c.isStuck)
        XCTAssertNil(c.corrected(13.3))
        // One that moves with the car is fine.
        var good = PortCalibration()
        for i in 0...30 { good.learn(raw: 13.3, car: 14.3, at: t0.addingTimeInterval(Double(i))) }
        for i in 0...30 { good.learn(raw: 11.6, car: 12.6, at: t0.addingTimeInterval(Double(600 + i))) }
        XCTAssertFalse(good.isStuck)
        XCTAssertEqual(good.corrected(11.2) ?? 0, 12.2, accuracy: 0.05)
    }

    /// Corrected isn't enough by itself: it has to be seen to move.
    func testAFrozenAdapterNeverJudgesABattery() {
        var c = PortCalibration()
        for i in 0...30 { c.learn(raw: 13.3, car: 12.7, at: t0.addingTimeInterval(Double(i))) }
        XCTAssertTrue(c.isKnown)
        XCTAssertFalse(c.isProven)
        for _ in 0...50 { c.observe(13.3) }
        XCTAssertFalse(c.isProven)
        XCTAssertTrue(c.words.contains("not yet seen to change"))
        // A real one shows itself as soon as the car is off.
        c.observe(11.9)
        XCTAssertTrue(c.isProven)
    }

    /// READY and charging until 15 s ago, then switched off.
    func testChargingThatHasStoppedIsntNow() {
        var s = (0...20).map { charging(t0.addingTimeInterval(Double($0) - 36), .ready) }
        s += (0...15).map { TwelveVoltSample(at: t0.addingTimeInterval(Double($0) - 15), power: .awake, bmsVolts: 12.6) }
        XCTAssertNotEqual(TwelveVoltAnalysis(samples: s, now: t0, codes: []).verdict, .chargingNormally)
    }

    func testOldStartUpLowsFromUncheckedAdaptersDontCount() {
        var old = TwelveVoltSnapshot(date: t0.addingTimeInterval(-86400), car: "x", sample: port(12.4, checked: false)[0], rested: true, verdict: .low, startLowestVolts: 9.9)
        old.portCalibrated = nil
        let now = (0...20).map { charging(t0.addingTimeInterval(Double($0) - 20), .ready) }
        XCTAssertEqual(TwelveVoltAnalysis(samples: now, now: t0, codes: [], history: [old]).verdict, .chargingNormally)
        old.portCalibrated = true
        XCTAssertEqual(TwelveVoltAnalysis(samples: now, now: t0, codes: [], history: [old]).verdict, .suspect)
    }

    private func port(_ volts: Double, checked: Bool, _ power: CarPower = .asleep) -> [TwelveVoltSample] {
        (0...10).map { TwelveVoltSample(at: t0.addingTimeInterval(Double($0) - 10), power: power, portVolts: volts, portCalibrated: checked) }
    }

    func testNoVerdictFromAnUncheckedAdapter() {
        for v in [11.0, 11.4, 12.2, 12.6] {
            let a = TwelveVoltAnalysis(samples: port(v, checked: false), now: t0, offFor: 5 * 3600, codes: [])
            XCTAssertEqual(a.verdict, .cantTell, "\(v)")
            XCTAssertTrue(a.reasons.contains { $0.contains("not checked against the car") })
        }
        XCTAssertEqual(TwelveVoltAnalysis(samples: port(11.4, checked: true), now: t0, codes: []).verdict, .flat)
        // Nor as evidence in the history, or from a start-up test.
        let s = TwelveVoltSnapshot(date: t0, car: "x", sample: port(11.9, checked: false)[0], rested: true, verdict: .cantTell)
        XCTAssertFalse(s.isLowAtRest)
        var test = StartUpTest(calibrated: false)
        for i in 0...10 { test.add(at: t0.addingTimeInterval(Double(i)), volts: 11.6) }
        XCTAssertEqual(test.phase, .waiting, "not called too weak")
        test.add(at: t0.addingTimeInterval(11), volts: 9.9)
        XCTAssertEqual(test.lowestVolts, 9.9)
        XCTAssertNil(test.evidenceVolts)
    }

    // MARK: History

    /// Driving from 8:24 pm at 14.3 V, then parked at 12.0 V. The history showed one entry: "8:24 pm, Off, 12.0 V".
    func testEachStateIsItsOwnEntry() throws {
        var log = VisitLog()
        var list: [TwelveVoltSnapshot] = []
        func read(_ s: Double, _ power: CarPower, _ volts: Double, _ verdict: TwelveVoltAnalysis.Verdict) {
            let at = t0.addingTimeInterval(s)
            guard let e = log.entry(power: power, verdict: verdict, at: at) else { return }
            var snapshot = TwelveVoltSnapshot(date: at, car: "x", sample: TwelveVoltSample(at: at, power: power, bmsVolts: volts), rested: nil, verdict: verdict)
            snapshot.id = e.id
            snapshot.since = e.since
            list = TwelveVoltSnapshot.adding(snapshot, to: list)
        }
        for i in 0...60 { read(Double(i * 20), i % 9 == 4 ? .unknown : .ready, 14.3, i < 2 ? .cantTell : .chargingNormally) }
        for i in 0...15 { read(1200 + Double(i + 1) * 15, .awake, 12.0, .lowNotRested) }
        for i in 0...5 { read(1500 + Double(i) * 15, .ready, 14.4, .chargingNormally) }

        XCTAssertEqual(list.map(\.power), [.ready, .awake, .ready], "driven again is a new entry")
        XCTAssertEqual(list.map(\.verdict), [.chargingNormally, .lowNotRested, .chargingNormally])
        XCTAssertEqual(list[0].volts, 14.3)
        XCTAssertEqual(list[0].since, t0)
        XCTAssertEqual(list[0].date, t0.addingTimeInterval(1200), "the time of the reading shown")
        XCTAssertEqual(list[1].volts, 12.0)
        XCTAssertEqual(list[1].since, t0.addingTimeInterval(1215))
        XCTAssertEqual(log.all, Set(list.map(\.id)))
        XCTAssertEqual(try JSONDecoder().decode(TwelveVoltSnapshot.self, from: JSONEncoder().encode(list[0])), list[0])
    }

    func testAFlickerIsNoEntryAndAVerdictIsKept() {
        var log = VisitLog()
        XCTAssertNil(log.entry(power: .ready, verdict: .chargingNormally, at: t0))
        XCTAssertNil(log.entry(power: .on, verdict: .cantTell, at: t0.addingTimeInterval(5)))
        XCTAssertNil(log.entry(power: .ready, verdict: .chargingNormally, at: t0.addingTimeInterval(8)))
        let good = log.entry(power: .ready, verdict: .chargingNormally, at: t0.addingTimeInterval(20))
        let bad = log.entry(power: .ready, verdict: .notCharging, at: t0.addingTimeInterval(90))
        XCTAssertNotNil(good)
        XCTAssertNotEqual(good?.id, bad?.id, "a fault is never overwritten")
        XCTAssertNil(log.entry(power: .ready, verdict: .cantTell, at: t0.addingTimeInterval(95)))
        XCTAssertEqual(log.entry(power: .ready, verdict: .notCharging, at: t0.addingTimeInterval(120))?.id, bad?.id)
    }

    // MARK: History after the 12 V battery was changed

    private static let ev6 = "KNAC381AFN5012345"

    /// 9:20 am: the VIN wasn't read just after the new battery went in, and the entry went under "EV6".
    func testEntriesFiledWithoutTheVINComeBack() throws {
        func entry(_ minutes: Double, _ car: String) -> TwelveVoltSnapshot {
            TwelveVoltSnapshot(date: t0.addingTimeInterval(minutes * 60), car: car, sample: charging(t0, .ready), rested: nil, verdict: .chargingNormally)
        }
        let list = [entry(0, Self.ev6), entry(48, "kia.ev6"), entry(50, "generic"), entry(69, Self.ev6)]
        let joined = try XCTUnwrap(TwelveVoltSnapshot.reuniting(list, vin: Self.ev6))
        XCTAssertEqual(joined.map(\.car), Array(repeating: Self.ev6, count: 4))
        XCTAssertEqual(joined.map(\.id), list.map(\.id), "nothing lost, nothing doubled")
        XCTAssertEqual(joined.map { $0.vinUnread == true }, [false, true, true, false])
        XCTAssertNil(TwelveVoltSnapshot.reuniting(joined, vin: Self.ev6), "once is enough")
        // Two of the same make: it could be either's.
        XCTAssertNil(TwelveVoltSnapshot.reuniting(list + [entry(80, "KNAC381AFP5099999")], vin: Self.ev6))
        // Someone else's car, or a petrol car's plain voltage, isn't taken.
        XCTAssertNil(TwelveVoltSnapshot.reuniting([entry(0, "hyundai.ioniq5")], vin: Self.ev6))
        let plain = TwelveVoltSnapshot(date: t0, car: "generic", sample: port(12.6, checked: true)[0], rested: nil, verdict: .restingNormal)
        XCTAssertNil(TwelveVoltSnapshot.reuniting([plain], vin: Self.ev6))
    }

    func testAnUnreadVINIsStillTheSameCar() {
        XCTAssertEqual(VIN.carried(read: nil, stored: Self.ev6, egmp: true), Self.ev6)
        XCTAssertNil(VIN.carried(read: nil, stored: Self.ev6, egmp: false), "a different kind of car")
        XCTAssertNil(VIN.carried(read: nil, stored: "WVWZZZ1KZAW000001", egmp: true))
        XCTAssertNil(VIN.carried(read: nil, stored: nil, egmp: true))
        XCTAssertEqual(VIN.carried(read: VIN("KNAC381AFP5099999"), stored: Self.ev6, egmp: true), "KNAC381AFP5099999", "what the car says wins")
    }

    func testEntriesFollowTheCarTheyTurnOutToBe() {
        let a = TwelveVoltSnapshot(date: t0, car: Self.ev6, sample: charging(t0, .ready), rested: nil, verdict: .chargingNormally)
        let b = TwelveVoltSnapshot(date: t0, car: Self.ev6, sample: charging(t0, .ready), rested: nil, verdict: .chargingNormally)
        XCTAssertEqual(TwelveVoltSnapshot.refiling([a, b], [b.id], to: "KNAC381AFP5099999").map(\.car), [Self.ev6, "KNAC381AFP5099999"])
    }

    // MARK: Graph range

    func testNoiseIsntDrawnAsADip() {
        let r = AxisRange.around([14.301, 14.303, 14.302])
        XCTAssertEqual(r.upperBound - r.lowerBound, 0.5, accuracy: 0.0001)
        XCTAssertTrue(r.contains(14.301) && r.contains(14.303))
        let wide = AxisRange.around([11.2, 14.4])
        XCTAssertGreaterThan(wide.upperBound, 14.4)
        XCTAssertLessThan(wide.lowerBound, 11.2)
        XCTAssertEqual(AxisRange.around([]), 0...0.5)
        XCTAssertEqual(AxisRange.around([12.6]).lowerBound, 12.35, accuracy: 0.0001)
    }

    // MARK: What the screen reads

    /// The main battery's voltage went missing when READY stopped using it.
    func testTheScreenReadsEverythingItShows() {
        let sensors = EGMPSensors.all.filter { TwelveVoltSample.sensorIDs.contains($0.id) }
        var v = Sensor.decode(sensors, request: ICCU.ldc, data: ICCUTests.charging)
        XCTAssertEqual(v.count, ICCU.sensors(ICCU.ldc).count)
        v.merge(Sensor.decode(sensors, request: EGMP.bmsMain, data: Self.driving)) { $1 }
        let sample = TwelveVoltSample(at: t0, values: v, portVolts: nil)
        XCTAssertEqual(sample.iccu?.ldcInputVolts ?? 0, 693.7, accuracy: 0.01)
        XCTAssertEqual(sample.iccu, ICCU.decode(ICCUTests.charging), "nothing the ICCU gives is dropped on the way")
        XCTAssertEqual(sample.bmsVolts ?? 0, 14.4, accuracy: 0.01)
        XCTAssertEqual(sample.power, .ready)
        for id in CarPower.sensorIDs { XCTAssertTrue(TwelveVoltSample.sensorIDs.contains(id), id) }
    }

    // MARK: Rested, or recently charging

    private func judge(_ volts: Double, _ power: CarPower = .asleep, offFor: Double? = 8 * 3600, chargedAgo: Double? = nil, failed: Double? = nil) -> TwelveVoltAnalysis {
        let s = (0...10).map { TwelveVoltSample(at: t0.addingTimeInterval(Double($0) - 10), power: power, bmsVolts: volts) }
        return TwelveVoltAnalysis(samples: s, now: t0, offFor: offFor, chargedAgo: chargedAgo, failedStartAgo: failed, codes: [])
    }

    private func advisesLoadTest(_ a: TwelveVoltAnalysis) -> Bool { a.nextSteps.contains { $0.contains("load tested") } }

    /// 8:48 pm: 12.1 V from the BMS, off but still awake.
    func testLowWhileAwakeIsntCalledLow() {
        let a = judge(12.1, .awake, offFor: nil)
        XCTAssertEqual(a.verdict, .lowNotRested)
        XCTAssertEqual(a.title, "Low, but not rested")
        XCTAssertTrue(a.summary.hasPrefix("Check again after a few hours"))
        XCTAssertFalse(advisesLoadTest(a))
        XCTAssertEqual(judge(12.1, offFor: nil).verdict, .lowNotRested, "not known to be rested")
        XCTAssertEqual(judge(12.1, offFor: 600).verdict, .lowNotRested)
        XCTAssertEqual(judge(12.1).verdict, .low)
        XCTAssertEqual(judge(11.8, .awake, offFor: nil).verdict, .flat)
    }

    func testAFailedStartKeepsTheLoadTestAdvice() {
        XCTAssertTrue(advisesLoadTest(judge(12.1, .awake, offFor: nil, failed: 3600)))
        XCTAssertTrue(advisesLoadTest(judge(12.7, failed: 5 * 86400)), "a good voltage doesn't cancel it")
        XCTAssertTrue(judge(12.7, failed: 5 * 86400).reasons.contains { $0.contains("failed to start 5 days ago") })
        XCTAssertFalse(advisesLoadTest(judge(12.7, failed: 60 * 86400)), "too long ago")
        XCTAssertFalse(advisesLoadTest(judge(12.7)))
    }

    func testAGoodReadingSoonAfterChargingIsntHealthy() {
        let a = judge(12.9, chargedAgo: 3600)
        XCTAssertEqual(a.verdict, .recentlyCharging)
        XCTAssertEqual(a.title, "Recently charging")
        XCTAssertFalse(a.reasons.contains { $0.contains("resting voltage") })
        XCTAssertEqual(judge(12.9, chargedAgo: 4 * 3600).verdict, .restingNormal)
        // Low straight after charging is worth saying.
        let low = judge(12.2, chargedAgo: 3600)
        XCTAssertEqual(low.verdict, .lowNotRested)
        XCTAssertTrue(low.reasons.contains { $0.contains("even though it was charging") })
        XCTAssertFalse(TwelveVoltAnalysis.isRested(.asleep, offFor: 8 * 3600, chargedAgo: 3600))
        XCTAssertTrue(TwelveVoltAnalysis.isRested(.asleep, offFor: 8 * 3600, chargedAgo: nil))
        XCTAssertFalse(TwelveVoltAnalysis.isRested(.awake, offFor: 8 * 3600, chargedAgo: nil))
    }

    // MARK: 7 and 8. The start-up test

    /// As the graph recorded it: 11.5 V, down to 11.2 V, then 12.6 V, on an adapter reading a volt low.
    private func realStart(_ test: inout StartUpTest, offset: Double, readyAfter: Double? = nil) {
        func add(_ s: Double, _ v: Double) { test.add(at: t0.addingTimeInterval(s), volts: v + offset) }
        for i in 0...30 { add(Double(i) * 0.5, 11.5) }
        add(15.5, 11.3); add(16, 11.2); add(16.5, 11.3)
        if let readyAfter { test.ready(at: t0.addingTimeInterval(readyAfter)) }
        for i in 0...130 { add(17.5 + Double(i) * 0.5, 12.6) }
    }

    func testTheRealStartWithTheOffset() {
        var test = StartUpTest(calibrated: true)
        realStart(&test, offset: 1.0)
        XCTAssertFalse(test.isWeak, "12.5 V once corrected")
        XCTAssertEqual(test.phase, .finished)
        XCTAssertEqual(test.restingVolts ?? 0, 12.5, accuracy: 0.001)
        XCTAssertEqual(test.lowestVolts ?? 0, 12.2, accuracy: 0.001)
        XCTAssertEqual(test.secondsToReady ?? 0, 2.5, accuracy: 0.01)
        XCTAssertTrue(test.readyFromVoltage)
        XCTAssertEqual(test.settledVolts ?? 0, 13.6, accuracy: 0.001)
    }

    func testTheRealStartWithoutAnOffset() {
        var test = StartUpTest(calibrated: false)
        realStart(&test, offset: 0, readyAfter: 17)
        XCTAssertFalse(test.isWeak, "an unchecked reading is never called too low")
        XCTAssertEqual(test.phase, .finished)
        XCTAssertEqual(test.lowestVolts ?? 0, 11.2, accuracy: 0.001)
        XCTAssertEqual(test.secondsToReady ?? 0, 2, accuracy: 0.01)
        XCTAssertFalse(test.readyFromVoltage, "the car said so")
        XCTAssertNil(test.evidenceVolts)
    }

    /// Read off the graph from 8:44 pm, 22 readings a second: Start was pressed a second and a half in, while
    /// the resting voltage was still being measured.
    func testTheTraceFromTheCar() {
        for offset in [0.0, 1.0] {
            var test = StartUpTest(calibrated: offset > 0)
            for i in 0..<(66 * 22) {
                let t = Double(i) / 22
                let v: Double
                switch t {
                case ..<1.27: v = 11.5
                case ..<1.36: v = 11.4
                case ..<1.5: v = 11.5
                case ..<1.58: v = 11.4
                case ..<3.23: v = 11.3
                case ..<3.77: v = 11.2
                case ..<3.86: v = 12.4
                default: v = i % 7 == 0 ? 12.7 : 12.6
                }
                test.add(at: t0.addingTimeInterval(t), volts: v + offset)
            }
            XCTAssertFalse(test.isWeak)
            XCTAssertEqual(test.phase, .finished)
            XCTAssertEqual(test.restingVolts ?? 0, 11.5 + offset, accuracy: 0.001)
            XCTAssertEqual(test.lowestVolts ?? 0, 11.2 + offset, accuracy: 0.001)
            XCTAssertEqual(test.secondsToReady ?? 0, 2.2, accuracy: 0.15)
            XCTAssertTrue(test.readyFromVoltage)
            XCTAssertEqual(test.settledVolts ?? 0, 12.6 + offset, accuracy: 0.11)
        }
    }

    func testStartPressedTooSoonIsStillCaught() {
        var test = StartUpTest()
        for i in 0...4 { test.add(at: t0.addingTimeInterval(Double(i) * 0.5), volts: 12.5) }
        test.add(at: t0.addingTimeInterval(2.5), volts: 11.8)
        test.ready(at: t0.addingTimeInterval(4))
        XCTAssertEqual(test.restingVolts, 12.5)
        XCTAssertEqual(test.lowestVolts, 11.8)
        XCTAssertEqual(test.secondsToReady ?? 0, 2, accuracy: 0.01)
    }

    /// Opening the door drops the voltage a minute before Start.
    func testAnEarlierDipIsntTheStart() {
        var test = StartUpTest()
        for i in 0...10 { test.add(at: t0.addingTimeInterval(Double(i)), volts: 12.6) }
        for i in 11...70 { test.add(at: t0.addingTimeInterval(Double(i)), volts: 12.3) }
        test.add(at: t0.addingTimeInterval(71), volts: 11.7)
        test.ready(at: t0.addingTimeInterval(73))
        XCTAssertEqual(test.lowestVolts, 11.7)
        XCTAssertEqual(test.secondsToReady ?? 0, 3, accuracy: 0.01)
    }

    // MARK: 3. Where a voltage came from

    func testThePortReadingIsCalledThat() {
        for state in [CarPower.unknown, .on, .ready] {
            let a = TwelveVoltAnalysis(samples: port(13.3, checked: false, state), now: t0, codes: [])
            XCTAssertTrue(a.reasons.contains { $0.hasPrefix("At the OBD port: 13.3 V") }, "\(state): \(a.reasons)")
            XCTAssertFalse(a.reasons.contains { $0.contains("12 V battery") }, "\(state)")
        }
        let bms = (0...10).map { TwelveVoltSample(at: t0.addingTimeInterval(Double($0) - 10), power: .on, bmsVolts: 12.4, portVolts: 11.4) }
        XCTAssertTrue(TwelveVoltAnalysis(samples: bms, now: t0, codes: []).reasons.contains("12 V battery: 12.4 V."))
    }

    // MARK: 4. Gaps

    func testTheGraphBreaksAtGaps() {
        var s = (0...9).map { charging(t0.addingTimeInterval(Double($0)), .ready) }
        // The phone was locked for five minutes, then only the adapter answered.
        s += (0...9).map { TwelveVoltSample(at: t0.addingTimeInterval(310 + Double($0)), power: .unknown, portVolts: 13.3) }
        s += (0...4).map { charging(t0.addingTimeInterval(320 + Double($0)), .ready) }
        XCTAssertEqual(TwelveVoltSample.segments(s) { $0.iccu?.batteryVolts }.map(\.count), [10, 5])
        XCTAssertEqual(TwelveVoltSample.segments(s) { $0.portVolts }.map(\.count), [10])
        XCTAssertEqual(Gaps.split([(t0, 1), (t0.addingTimeInterval(60), 2)]).count, 2)
        XCTAssertTrue(Gaps.split([(t0, nil)]).isEmpty)
    }

    // MARK: 5. Silence while driving

    func testSilenceWhileDrivingIsntAsleep() {
        XCTAssertEqual(CarPower.whenSilent(lastSeen: .ready, secondsAgo: 30), .unknown)
        XCTAssertEqual(CarPower.whenSilent(lastSeen: .ready, secondsAgo: 3600), .unknown, "an hour of silence isn't proof")
        XCTAssertEqual(CarPower.whenSilent(lastSeen: .ready, secondsAgo: 3 * 3600), .asleep)
        XCTAssertEqual(CarPower.whenSilent(lastSeen: .awake, secondsAgo: 30), .asleep)
        XCTAssertEqual(CarPower.whenSilent(lastSeen: nil, secondsAgo: 0), .asleep)
    }

    // MARK: 6. VCMS

    func testVCMSIsAskedAndNamedWhenSilent() async throws {
        XCTAssertEqual(ECU.named(0x744).name, "Charging management (VCMS)")
        XCTAssertTrue(ECU.egmp.contains { $0.header == 0x744 })
        XCTAssertTrue(Diagnostics.twelveVoltModules.contains { $0.header == 0x744 })
        var car = DemoScenario.notCharging.car(now: t0)
        car.modules.remove(0x744)
        let found = try await Diagnostics(elm: ELM327(transport: FakeOBDAdapter(car: car)), pause: { _ in }).scanCodes(Diagnostics.twelveVoltModules)
        XCTAssertEqual(Diagnostics.missing(from: found, asked: Diagnostics.twelveVoltModules), ["Charging management (VCMS)"])
        XCTAssertTrue(TroubleCode(code: "P0D94", failureType: 0x92, ecuHeader: 0x744).concernsTwelveVolt)
    }

    // MARK: The adapter's log

    func testTheLogKeepsRepliesButNotTheVIN() async throws {
        let elm = ELM327(transport: FakeOBDAdapter())
        try await elm.initialise()
        _ = try await elm.readVoltage()
        _ = await Diagnostics(elm: elm).vin()
        let log = await elm.log
        XCTAssertEqual(log.first { $0.command == "ATRV" }?.reply, "14.7V")
        XCTAssertEqual(log.first { $0.command == "0902" }?.reply, "(VIN left out)")
        let json = String(decoding: RawData.json([], sensors: [], car: "x", vin: nil, at: t0, log: log), as: UTF8.self)
        XCTAssertTrue(json.contains("\"adapterLog\""))
    }
}
