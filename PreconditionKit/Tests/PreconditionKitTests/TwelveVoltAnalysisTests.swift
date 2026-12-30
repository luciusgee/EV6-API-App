import Foundation
import XCTest
@testable import PreconditionKit

final class TwelveVoltAnalysisTests: XCTestCase {
    private typealias Verdict = TwelveVoltAnalysis.Verdict

    private func reading(ldcV: Double = 14.7, ldcA: Double = 12, amps: Double = 3, soc: Double? = 80, volts: Double = 14.6) -> ICCU.Reading {
        var r = ICCU.Reading()
        r.ldcVolts = ldcV
        r.ldcAmps = ldcA
        r.ldcInputVolts = 700
        r.batteryAmps = amps
        r.batterySocPercent = soc
        r.batteryVolts = volts
        return r
    }

    /// One sample a second, ending at t0.
    private func run(_ seconds: Int, _ power: CarPower, _ make: (Int) -> ICCU.Reading?, port: Double? = nil, checked: Bool = true) -> [TwelveVoltSample] {
        (0...seconds).map { TwelveVoltSample(at: t0.addingTimeInterval(Double($0 - seconds)), power: power, iccu: make($0), portVolts: port, portCalibrated: checked) }
    }

    private func judge(_ s: [TwelveVoltSample], offFor: Double? = nil, history: [TwelveVoltSnapshot] = [], codes: [TroubleCode]? = [], startLowest: Double? = nil) -> TwelveVoltAnalysis {
        TwelveVoltAnalysis(samples: s, now: t0, offFor: offFor, codes: codes, history: history, startLowestVolts: startLowest)
    }

    // MARK: Charging

    func testChargingNormally() {
        let a = judge(run(20, .ready, { _ in self.reading() }))
        XCTAssertEqual(a.verdict, .chargingNormally)
        XCTAssertTrue(a.summary.contains("not that the battery is good"))
        XCTAssertFalse(a.isUrgent)
        // The edges of the range, and a current near zero.
        for v in [13.5, 15.1] { XCTAssertEqual(judge(run(20, .ready, { _ in self.reading(ldcV: v, amps: -0.8) })).verdict, .chargingNormally) }
        for v in [13.4, 15.2] { XCTAssertEqual(judge(run(20, .ready, { _ in self.reading(ldcV: v) })).verdict, .cantTell) }
    }

    func testToppedUpIsNotAFault() {
        let a = judge(run(300, .ready, { _ in self.reading(ldcV: 12.9, ldcA: 0, amps: -5, soc: 90, volts: 12.6) }))
        XCTAssertEqual(a.verdict, .toppedUp)
        XCTAssertTrue(a.summary.contains("isn't a fault"))
        XCTAssertFalse(a.isUrgent)
    }

    func testNotChargingNeedsAMinute() {
        let idle = { (_: Int) in self.reading(ldcV: 11.9, ldcA: 0, amps: -26, soc: 66, volts: 11.9) }
        XCTAssertEqual(judge(run(59, .ready, idle)).verdict, .cantTell)
        let a = judge(run(60, .ready, idle))
        XCTAssertEqual(a.verdict, .notCharging)
        XCTAssertTrue(a.isUrgent)
        XCTAssertTrue(a.nextSteps.contains { $0.contains("Don't rely on the car") })
    }

    func testABriefDipIsNotAFault() {
        let s = run(120, .ready) { i in (50...53).contains(i) ? self.reading(ldcV: 12.2, ldcA: 0, amps: -30, volts: 12.2) : self.reading() }
        XCTAssertEqual(judge(s).verdict, .chargingNormally)
        // The last reading alone is a dip.
        let end = run(120, .ready) { i in i == 120 ? self.reading(ldcV: 12.2, ldcA: 0, amps: -30, volts: 12.2) : self.reading() }
        XCTAssertEqual(judge(end).verdict, .chargingNormally)
    }

    func testAStrayReadingDoesntHideAFault() {
        let s = run(90, .ready) { i in i == 45 ? self.reading() : self.reading(ldcV: 11.9, ldcA: 0, amps: -26, soc: 66, volts: 11.9) }
        XCTAssertEqual(judge(s).verdict, .notCharging)
        // Charging for a while in the middle does restart the count.
        let back = run(90, .ready) { i in (50...60).contains(i) ? self.reading() : self.reading(ldcV: 11.9, ldcA: 0, amps: -26, soc: 66, volts: 11.9) }
        XCTAssertEqual(judge(back).verdict, .cantTell)
    }

    func testFallingVoltageCountsAbove12point8() {
        XCTAssertEqual(judge(run(70, .ready) { i in self.reading(ldcV: 13, ldcA: 0, amps: -10, soc: 85, volts: 13.1 - Double(i) * 0.002) }).verdict, .notCharging)
        XCTAssertEqual(judge(run(70, .ready) { _ in self.reading(ldcV: 13, ldcA: 0, amps: -10, soc: 85, volts: 13.0) }).verdict, .cantTell)
    }

    func testAGapStartsAgain() {
        var s = run(90, .ready) { _ in self.reading(ldcV: 11.9, ldcA: 0, amps: -26, soc: 66, volts: 11.9) }
        s.removeSubrange(50..<70)
        XCTAssertEqual(judge(s).verdict, .cantTell)
    }

    func testNoVerdictFromOneSampleOldSamplesOrUnknownREADY() {
        XCTAssertEqual(judge(run(0, .ready, { _ in self.reading() })).verdict, .cantTell)
        XCTAssertEqual(judge([]).verdict, .cantTell)
        let old = TwelveVoltAnalysis(samples: run(20, .ready, { _ in self.reading() }), now: t0.addingTimeInterval(60), codes: [])
        XCTAssertEqual(old.verdict, .cantTell)
        let unknown = judge(run(90, .unknown, { _ in self.reading(ldcA: 0, amps: -26, soc: 60, volts: 11.9) }))
        XCTAssertEqual(unknown.verdict, .cantTell)
        XCTAssertTrue(unknown.notChecked.contains { $0.hasPrefix("READY") })
        XCTAssertEqual(judge(run(90, .on, { _ in self.reading(ldcA: 0, amps: -26, soc: 60, volts: 11.9) })).verdict, .cantTell)
    }

    func testWithoutTheICCU() {
        let a = TwelveVoltAnalysis(samples: run(20, .ready, { _ in nil }, port: 14.5), now: t0, iccuUnsupported: true)
        XCTAssertEqual(a.verdict, .cantTell)
        XCTAssertTrue(a.notChecked.contains { $0.contains("not available on this car") })
        XCTAssertTrue(a.notChecked.contains { $0.hasPrefix("Trouble codes") })
    }

    /// The ICCU goes quiet while the BMS keeps answering.
    func testSilentICCUEndsTheVerdict() {
        var s = run(30, .ready) { _ in self.reading() }
        for i in 1...21 { s.append(TwelveVoltSample(at: t0.addingTimeInterval(Double(i)), power: .ready, bmsVolts: 11.8)) }
        let a = TwelveVoltAnalysis(samples: s, now: t0.addingTimeInterval(21), codes: [])
        XCTAssertEqual(a.verdict, .cantTell)
        XCTAssertTrue(a.notChecked.contains { $0.contains("isn't answering") })
    }

    func testOneReadingRepeatedIsntATrend() {
        let s = (0...9).map { TwelveVoltSample(at: t0.addingTimeInterval(Double($0) - 9), power: .ready, iccu: self.reading(), iccuAt: t0.addingTimeInterval(-9)) }
        XCTAssertEqual(judge(s).verdict, .cantTell)
    }

    func testSilentModulesAreNamed() {
        let a = TwelveVoltAnalysis(samples: run(20, .ready) { _ in self.reading() }, now: t0, codes: [], silentModules: ["ICCU"])
        XCTAssertTrue(a.notChecked.contains("Trouble codes in ICCU: no answer."))
    }

    // MARK: Off

    func testASilentCarAtChargingVoltageIsntOff() {
        let a = judge(run(10, .asleep, { _ in nil }, port: 14.6), offFor: 5 * 3600)
        XCTAssertEqual(a.verdict, .cantTell)
        XCTAssertFalse(a.title.contains("normal"))
    }

    func testRestingVoltages() {
        func off(_ v: Double, for t: Double? = 5 * 3600) -> TwelveVoltAnalysis { judge(run(10, .asleep, { _ in nil }, port: v), offFor: t) }
        XCTAssertEqual(off(11.7).verdict, .flat)
        XCTAssertEqual(off(11.8).verdict, .low)
        XCTAssertEqual(off(12.1).verdict, .low)
        XCTAssertEqual(off(12.2).verdict, .restingNormal)
        XCTAssertEqual(off(12.6).verdict, .restingNormal)
        XCTAssertTrue(off(12.6).reasons.contains { $0.contains("OBD port") })
        XCTAssertFalse(off(12.6).notChecked.contains { $0.contains("A rested voltage") })
        XCTAssertEqual(off(12.1, for: 600).verdict, .notRested)
        XCTAssertEqual(off(11.0, for: nil).verdict, .notRested)
        for v in [11.4, 12.0, 12.1] {
            let a = off(v)
            XCTAssertTrue(a.title.contains("ow charge"))
            XCTAssertTrue(a.summary.contains("something draining it") && a.summary.contains("not being charged"), "every cause, not just the battery")
        }
        XCTAssertTrue(off(12.6, for: 600).notChecked.contains { $0.contains("rested") })
        XCTAssertTrue(off(12.6, for: nil).notChecked.contains { $0.contains("rested") })
    }

    // MARK: Suspect

    private func visit(_ daysAgo: Double, _ power: CarPower, _ volts: Double, rested: Bool? = true, _ verdict: Verdict) -> TwelveVoltSnapshot {
        var s = TwelveVoltSnapshot(date: t0.addingTimeInterval(-daysAgo * 86400), car: "x", sample: TwelveVoltSample(at: t0, power: power, portVolts: volts, portCalibrated: true), rested: rested, verdict: verdict)
        if power == .asleep, rested == true { s.restedVolts = volts }
        return s
    }

    func testSuspectNeedsRepeatedLowsDespiteCharging() {
        let charging = run(20, .ready, { _ in self.reading() })
        let lows = [visit(9, .asleep, 12.0, .low), visit(6, .asleep, 12.1, .low), visit(3, .asleep, 12.1, .low)]
        XCTAssertEqual(judge(charging, history: lows).verdict, .suspect)
        XCTAssertEqual(judge(charging, history: Array(lows.prefix(2))).verdict, .chargingNormally, "twice isn't enough")
        XCTAssertEqual(judge(charging, history: [visit(3.5, .asleep, 12.1, .low), visit(3.05, .asleep, 12.1, .low), lows[2]]).verdict, .chargingNormally, "the same day")
        XCTAssertEqual(judge(charging, history: lows.map { var s = $0; s.restedVolts = nil; return s }).verdict, .chargingNormally, "not known to be rested")
        XCTAssertEqual(judge(charging, history: [visit(90, .asleep, 12.1, .low), visit(85, .asleep, 12.1, .low), visit(80, .asleep, 12.1, .low)]).verdict, .chargingNormally, "too long ago")
        // Never seen charging: the charger could be the cause.
        let off = judge(run(10, .asleep, { _ in nil }, port: 12.1), offFor: 5 * 3600, history: lows)
        XCTAssertEqual(off.verdict, .low)
        XCTAssertTrue(off.notChecked.contains { $0.contains("the charger could be the cause") })
        // Draining now, not yet for a minute: that's what to show, not the battery's past.
        let draining = judge(run(30, .ready, { _ in self.reading(ldcV: 11.9, ldcA: 0, amps: -26, soc: 66, volts: 11.9) }), history: lows + [visit(1, .ready, 14.5, .chargingNormally)])
        XCTAssertEqual(draining.verdict, .cantTell)
        XCTAssertEqual(draining.title, "Not charging so far")
        // Not charging now matters more.
        let idle = run(70, .ready, { _ in self.reading(ldcV: 11.9, ldcA: 0, amps: -26, soc: 66, volts: 11.9) })
        XCTAssertEqual(judge(idle, history: lows + [visit(1, .ready, 14.5, .chargingNormally)]).verdict, .notCharging)
    }

    func testAStartUpDipIsComparedNotJudged() {
        let charging = run(20, .ready, { _ in self.reading() })
        XCTAssertEqual(judge(charging, startLowest: 10.1).verdict, .chargingNormally)
        XCTAssertTrue(judge(charging, startLowest: 10.1).reasons.contains { $0.contains("No comparison yet") })
        let past = (1...3).map { i -> TwelveVoltSnapshot in var s = visit(Double(i), .asleep, 12.2, .notRested); s.startLowestVolts = 11.8; return s }
        XCTAssertTrue(judge(charging, history: past, startLowest: 11.8).reasons.contains { $0.contains("About usual for this car") })
        let low = judge(charging, history: past, startLowest: 11.3)
        XCTAssertTrue(low.reasons.contains { $0.contains("Lower than usual") })
        XCTAssertEqual(low.verdict, .chargingNormally)
        XCTAssertEqual(StartUpComparison.of(11.8, history: past.map { var s = $0; s.portCalibrated = nil; return s }), .tooFew(0))
    }

    func testCodesAreEvidenceNotAVerdict() {
        let recall = TroubleCode(code: "P1A90", failureType: 0x96, status: 0x08, ecuHeader: 0x7E5)
        let a = judge(run(20, .ready, { _ in self.reading() }), codes: [recall, TroubleCode(code: "C1611", ecuHeader: 0x7D1)])
        XCTAssertEqual(a.verdict, .chargingNormally)
        XCTAssertTrue(a.reasons.contains { $0.contains("P1A90-96: DC/DC converter input voltage sensor fault") })
        XCTAssertFalse(a.reasons.contains { $0.contains("C1611") })
        XCTAssertTrue(a.nextSteps.contains { $0.contains("recall") })
    }

    func testNeverSaysSafeToDrive() {
        for scenario in DemoScenario.allCases {
            let a = judge(run(70, .ready, { _ in self.reading() }), history: scenario.history(now: t0, car: "x"))
            let text = ([a.title, a.summary] + a.reasons + a.nextSteps + a.notChecked).joined(separator: " ").lowercased()
            XCTAssertFalse(text.contains("safe to drive"))
        }
    }

    // MARK: READY

    private func power(_ v: [String: Double]) -> CarPower { CarPower(values: v) }

    func testREADYFromMovementGearOrParkWithThePowerOn() {
        XCTAssertEqual(power(["vcuSpeed": 58]), .ready)
        XCTAssertEqual(power(["speed": 30, "ignition": 0, "hvLive": 0]), .ready, "moving beats everything")
        XCTAssertEqual(power(["rpmRear": 3608]), .ready)
        XCTAssertEqual(power(["gear": 5, "speed": 0]), .ready, "in D at the lights")
        XCTAssertEqual(power(["gear": 7]), .ready)
        XCTAssertEqual(power(["gear": 0, "speed": 0, "hvLive": 1, "charger": 0, "ignition": 1]), .ready)
        XCTAssertEqual(power(["rpmRear": 32767]), .unknown, "a garbled reply isn't movement")
    }

    func testAnActiveICCUIsNoProofOfREADY() {
        let iccu = ["ldcInputVolts": 722.0, "ldcVolts": 14.4, "ldcAmps": 16]
        XCTAssertEqual(power(iccu), .unknown)
        XCTAssertEqual(power(iccu.merging(["hvLive": 1, "charger": 1, "ignition": 0, "gear": 0]) { $1 }), .charging)
        XCTAssertEqual(power(iccu.merging(["hvLive": 1, "charger": 0, "ignition": 0, "gear": 0]) { $1 }), .toppingUp)
        XCTAssertEqual(power(iccu.merging(["hvLive": 1, "charger": 0]) { $1 }), .unknown, "no ignition flag on some newer cars")
        XCTAssertEqual(power(["hvLive": 0, "ignition": 1, "gear": 0]), .on)
        XCTAssertEqual(power(["hvLive": 0, "ignition": 0]), .awake)
        XCTAssertEqual(power(["ignition": 1]), .unknown, "the gateway's flag alone is no proof")
    }

    // MARK: ATRV

    func testPortVoltage() async throws {
        XCTAssertEqual(ELM327.voltage(from: "12.4V\r\r>"), .volts(12.4))
        XCTAssertEqual(ELM327.voltage(from: "ATRV\r12.4 V\r>"), .volts(12.4))
        XCTAssertEqual(ELM327.voltage(from: "14.1\r>"), .volts(14.1))
        XCTAssertEqual(ELM327.voltage(from: "?\r\r>"), .unsupported)
        XCTAssertEqual(ELM327.voltage(from: "STOPPED\r\r>"), .unreadable, "still busy with an earlier request")
        XCTAssertEqual(ELM327.voltage(from: "UNABLE TO CONNECT\r\r>"), .unreadable)
        XCTAssertEqual(ELM327.voltage(from: "0.0V\r>"), .unreadable)
        XCTAssertEqual(ELM327.voltage(from: ">"), .unreadable)

        // A silent car still has a port voltage.
        let adapter = FakeOBDAdapter(car: DemoScenario.asleepFlat.car(now: t0), now: { t0 })
        let elm = ELM327(transport: adapter)
        try await elm.initialise()
        let bms = try? await elm.read(EGMP.bmsMain)
        XCTAssertNil(bms)
        let volts = try await elm.readVoltage()
        XCTAssertEqual(volts, .volts(11.4))
        adapter.car.aux.readsPortVoltage = false
        let none = try await elm.readVoltage()
        XCTAssertEqual(none, .unsupported)
    }

    // MARK: Every demo, from the adapter up

    func testEveryDemoScenarioGivesItsVerdict() async throws {
        for scenario in DemoScenario.allCases {
            let clock = MutableTime(t0)
            let adapter = FakeOBDAdapter(car: scenario.car(now: t0), now: { clock.now() })
            let elm = ELM327(transport: adapter)
            try await elm.initialise()
            let availability = await ICCU.probe(elm)
            var request = ICCU.ldc
            if case .available(let r) = availability { request = r }
            let sensors = EGMPSensors.sensors(iccu: request).filter { TwelveVoltSample.sensorIDs.contains($0.id) }
            var samples: [TwelveVoltSample] = []
            var calibration = scenario.calibration
            for _ in 0...70 {
                var values: [String: Double] = [:]
                for r in LivePoller.requests(for: sensors) {
                    if let d = try? await elm.read(r) { values.merge(Sensor.decode(sensors, request: r, data: d)) { $1 } }
                }
                let port = try await elm.readVoltage().value
                if let port, let car = values["aux12Volts"] { calibration.learn(raw: port, car: car, at: clock.now()) }
                let corrected = port.flatMap(calibration.corrected)
                samples.append(TwelveVoltSample(at: clock.now(), values: values, portVolts: corrected ?? port, portCalibrated: corrected != nil, power: values.isEmpty ? .asleep : nil))
                clock.advance(1)
            }
            let a = TwelveVoltAnalysis(samples: samples, now: clock.now(), offFor: scenario.offFor, chargedAgo: scenario.chargedAgo, codes: [], history: scenario.history(now: t0, car: "demo"))
            XCTAssertEqual(a.verdict, scenario.expected, "\(scenario): \(a)")
            XCTAssertEqual(availability, scenario == .newer ? .available(ICCU.ldc2025) : samples[0].power == .asleep || [.lowAwake, .pluggedInSilent].contains(scenario) ? .asleep : .available(ICCU.ldc))
        }
    }

    // MARK: Start-up test

    func testStartUp() async throws {
        let clock = MutableTime(t0)
        var car = FakeOBDAdapter.Car()
        car.startsAt = t0.addingTimeInterval(8)
        let elm = ELM327(transport: FakeOBDAdapter(car: car, now: { clock.now() }))
        try await elm.initialise()
        var test = StartUpTest()
        let sensors = EGMPSensors.all.filter { CarPower.sensorIDs.contains($0.id) }
        while test.phase != .finished, clock.now() < t0.addingTimeInterval(200) {
            if let v = try await elm.readVoltage().value { test.add(at: clock.now(), volts: v) }
            var values: [String: Double] = [:]
            for r in LivePoller.requests(for: sensors) {
                if let d = try? await elm.read(r) { values.merge(Sensor.decode(sensors, request: r, data: d)) { $1 } }
            }
            if CarPower(values: values) == .ready { test.ready(at: clock.now()) }
            clock.advance(0.2)
        }
        XCTAssertEqual(test.phase, .finished)
        XCTAssertEqual(test.restingVolts, 12.6)
        XCTAssertEqual(test.lowestVolts ?? 0, 11.4, accuracy: 0.11)
        XCTAssertEqual(test.secondsToReady ?? 0, FakeOBDAdapter.startTime, accuracy: 0.45)
        XCTAssertEqual(test.settledVolts, 14.8)
        XCTAssertEqual(test.samplesPerSecond, 5, accuracy: 0.1)
    }

    func testStartUpWarnsAboutAWeakBatteryButKeepsRecording() {
        var test = StartUpTest()
        for i in 0...10 { test.add(at: t0.addingTimeInterval(Double(i)), volts: 11.4) }
        XCTAssertTrue(test.isWeak)
        XCTAssertEqual(test.phase, .waiting)
        test.add(at: t0.addingTimeInterval(11), volts: 10.2)
        test.add(at: t0.addingTimeInterval(13), volts: 14.4)
        XCTAssertEqual(test.lowestVolts, 10.2)
        XCTAssertEqual(test.secondsToReady ?? 0, 3, accuracy: 0.01)
    }

    func testNoDipSeenStaysNone() {
        var test = StartUpTest()
        for i in 0...6 { test.add(at: t0.addingTimeInterval(Double(i)), volts: 12.4) }
        test.ready(at: t0.addingTimeInterval(7))
        for i in 8...70 { test.add(at: t0.addingTimeInterval(Double(i)), volts: 14.5) }
        XCTAssertEqual(test.phase, .finished)
        XCTAssertNil(test.lowestVolts)
        XCTAssertEqual(test.settledVolts, 14.5)
    }

    func testStartUpStopsWaiting() {
        var test = StartUpTest()
        for i in 0...301 { test.add(at: t0.addingTimeInterval(Double(i)), volts: 12.5) }
        XCTAssertEqual(test.phase, .noStart)
        XCTAssertTrue(test.isOver)
    }

    func testStartUpGivesUpWithoutREADY() {
        var test = StartUpTest()
        for i in 0...10 { test.add(at: t0.addingTimeInterval(Double(i)), volts: 12.5) }
        XCTAssertEqual(test.phase, .waiting)
        for i in 11...140 { test.add(at: t0.addingTimeInterval(Double(i)), volts: 11.5) }
        XCTAssertEqual(test.phase, .finished)
        XCTAssertNil(test.secondsToReady)
        XCTAssertEqual(test.lowestVolts, 11.5)
    }

    func testHistoryIsCappedPerCar() {
        var list = [TwelveVoltSnapshot(date: t0, car: "other", sample: TwelveVoltSample(at: t0, power: .asleep, portVolts: 12.5), rested: nil, verdict: .restingNormal)]
        for i in 0..<(TwelveVoltSnapshot.limitPerCar + 5) {
            list = TwelveVoltSnapshot.adding(visit(Double(200 - i), .asleep, 12.5, .restingNormal), to: list)
        }
        XCTAssertEqual(list.filter { $0.car == "x" }.count, TwelveVoltSnapshot.limitPerCar)
        XCTAssertEqual(list.filter { $0.car == "other" }.count, 1)
        XCTAssertEqual(list.first?.date, t0.addingTimeInterval(-195 * 86400))
        var last = list.last!
        last.verdict = .low
        XCTAssertEqual(TwelveVoltSnapshot.adding(last, to: list).count, list.count, "the same visit is updated")
    }

    func testMaskedVIN() {
        XCTAssertEqual(VIN.masked("KNAC381AFN5012345"), "KNA••••••••••2345")
        XCTAssertEqual(VIN.masked("SHORT"), "•••••")
    }

    func testSnapshotRoundTrips() throws {
        let s = TwelveVoltSnapshot(date: t0, car: "VIN", sample: TwelveVoltSample(at: t0, power: .ready, iccu: reading(), portVolts: 14.4), rested: false, verdict: .chargingNormally, odometerKm: 168_878)
        XCTAssertEqual(try JSONDecoder().decode(TwelveVoltSnapshot.self, from: JSONEncoder().encode(s)), s)
        XCTAssertEqual(s.volts, 14.6)
    }
}
