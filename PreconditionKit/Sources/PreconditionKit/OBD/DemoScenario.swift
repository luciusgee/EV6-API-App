import Foundation

/// Simulated 12 V situations, to see every verdict without a car.
public enum DemoScenario: String, CaseIterable, Identifiable, Sendable {
    case healthy, driving, toppedUp, weakBattery, lowAwake, justCharged, newBattery, pluggedIn, pluggedInSilent, notCharging, asleepFlat, newer

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .healthy: return "Healthy and charging"
        case .driving: return "Driving"
        case .toppedUp: return "Topped up, charging paused"
        case .weakBattery: return "Low at rest again and again"
        case .lowAwake: return "Off, still awake"
        case .justCharged: return "Just charged"
        case .newBattery: return "Battery just replaced"
        case .pluggedIn: return "Plugged in, topping up"
        case .pluggedInSilent: return "Plugged in, ICCU silent"
        case .notCharging: return "READY but not charging"
        case .asleepFlat: return "Asleep with a flat 12 V"
        case .newer: return "2025-on car"
        }
    }

    /// The verdict the app should reach.
    public var expected: TwelveVoltAnalysis.Verdict {
        switch self {
        case .healthy, .driving, .newer, .newBattery, .pluggedIn: return .chargingNormally
        case .toppedUp: return .toppedUp
        case .weakBattery: return .suspect
        case .lowAwake: return .awake
        case .justCharged: return .recentlyCharging
        case .pluggedInSilent: return .cantTell
        case .notCharging: return .notCharging
        case .asleepFlat: return .flat
        }
    }

    public func car(now: Date) -> FakeOBDAdapter.Car {
        var car = FakeOBDAdapter.Car()
        switch self {
        case .healthy:
            break
        case .driving:
            // As seen on a real 2022 EV6, with an adapter that reads a volt low.
            car.drive = .cruising(since: now)
            car.packVolts = 722
            car.aux.ldcInputVolts = 722
            car.aux.ldcVolts = 14.4
            car.aux.ldcAmps = 16
            car.aux.batteryVolts = 14.3
            car.aux.batteryAmps = 2.4
            car.aux.portError = -1.0
        case .toppedUp:
            car.aux.socPercent = 96
            car.aux.batteryVolts = 12.92
            car.aux.batteryAmps = -4.2
            car.aux.ldcVolts = 12.95
            car.aux.ldcAmps = 0
        case .weakBattery:
            car.asleep = true
            car.aux.restingVolts = 12.0
            car.aux.startDip = 2.1
            car.aux.socPercent = 58
            car.aux.batteryAmps = 24
            car.aux.ldcAmps = 41
        case .lowAwake:
            // As on a real EV6 a few minutes after a drive.
            car.ready = false
            car.modules.remove(ICCU.header)
            car.aux.batteryVolts = 12.1
        case .justCharged:
            car.asleep = true
            car.aux.restingVolts = 12.9
        case .newBattery:
            // As on a real EV6 just after a new battery: no charge %, and a lower output.
            car.aux.socPercent = 255
            car.aux.ldcVolts = 13.6
            car.aux.batteryVolts = 13.5
        case .pluggedIn:
            car.pluggedIn = true
        case .pluggedInSilent:
            car.pluggedIn = true
            car.modules.remove(ICCU.header)
        case .notCharging:
            car.aux.ldcTempC = 19
            car.aux.ldcVolts = 11.865
            car.aux.ldcAmps = 0
            car.aux.ldcInputVolts = 7.1
            car.aux.batteryAmps = -26.09
            car.aux.socPercent = 66
            car.aux.batteryVolts = 11.892
            car.aux.batteryTempC = 18
            car.aux.dropPerMinute = 0.05
            car.aux.drainsFrom = now
            car.storedCodes = [TroubleCode(code: "U0594", ecuHeader: 0x7E0, raw: [0xC5, 0x94])]
            car.permanentCodes = [
                TroubleCode(code: "P0C17", ecuHeader: 0x7E0, raw: [0x0C, 0x17]),
                TroubleCode(code: "U0594", ecuHeader: 0x7E0, raw: [0xC5, 0x94]),
            ]
            car.codes[0x7E5] = [TroubleCode(code: "P1A90", failureType: 0x96, status: 0x09, ecuHeader: 0x7E5, raw: [0x1A, 0x90, 0x96])]
            car.codes[ECU.vcms] = [TroubleCode(code: "P0D94", failureType: 0x92, status: 0x08, ecuHeader: ECU.vcms, raw: [0x0D, 0x94, 0x92])]
        case .asleepFlat:
            car.asleep = true
            car.aux.restingVolts = 11.4
        case .newer:
            car.iccuDID = 0xE101
            car.vin = "KNAC381AFS5012345"
        }
        return car
    }

    /// What's already known about the simulated adapter's own voltage reading: nothing while driving, so the
    /// app can be seen learning it.
    public var calibration: PortCalibration {
        self == .driving ? PortCalibration() : PortCalibration(offset: 0)
    }

    /// How long the simulated car has been off.
    public var offFor: Double? { [.weakBattery, .asleepFlat, .justCharged].contains(self) ? 8 * 3600 : nil }

    /// How long since the simulated car's 12 V battery was charging.
    public var chargedAgo: Double? { self == .justCharged ? 3600 : nil }

    /// The simulated car's other records.
    public func log(now: Date, car: String) -> TwelveVoltLog {
        var log = TwelveVoltLog()
        guard self == .newBattery else { return log }
        log.batteries = [FittedBattery(car: car, date: now.addingTimeInterval(-3600), make: "Demo", model: "AGM 60")]
        log.loadTests = [LoadTest(car: car, date: now.addingTimeInterval(-3900), volts: 12.6, measuredCCA: 455, ratedCCA: 540, healthPercent: 84, milliohms: 5.9, verdict: .good)]
        return log
    }

    /// Earlier visits, for verdicts that need them. Only ever shown in the demo, never saved.
    public func history(now: Date, car: String) -> [TwelveVoltSnapshot] {
        guard self == .weakBattery else { return [] }
        func visit(_ daysAgo: Double, _ sample: TwelveVoltSample, _ verdict: TwelveVoltAnalysis.Verdict) -> TwelveVoltSnapshot {
            var s = TwelveVoltSnapshot(date: now.addingTimeInterval(-daysAgo * 86400), car: car, sample: sample, rested: sample.power.isOff, verdict: verdict)
            if s.power.isOff { s.restedVolts = s.volts }
            return s
        }
        var charging = ICCU.Reading()
        charging.batteryVolts = 14.6
        charging.batteryAmps = 18
        charging.batterySocPercent = 71
        charging.ldcVolts = 14.8
        charging.ldcAmps = 33
        return [
            visit(9, TwelveVoltSample(at: now, power: .asleep, portVolts: 12.1, portCalibrated: true), .low),
            visit(8.9, TwelveVoltSample(at: now, power: .ready, iccu: charging), .chargingNormally),
            visit(4, TwelveVoltSample(at: now, power: .asleep, portVolts: 12.1, portCalibrated: true), .low),
        ]
    }
}
