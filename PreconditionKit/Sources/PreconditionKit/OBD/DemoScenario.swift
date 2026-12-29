import Foundation

/// Simulated 12 V situations, to see every verdict without a car.
public enum DemoScenario: String, CaseIterable, Identifiable, Sendable {
    case healthy, toppedUp, weakBattery, notCharging, asleepFlat, newer

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .healthy: return "Healthy and charging"
        case .toppedUp: return "Topped up, charging paused"
        case .weakBattery: return "Weak battery, asleep"
        case .notCharging: return "READY but not charging"
        case .asleepFlat: return "Asleep with a flat 12 V"
        case .newer: return "2025-on car"
        }
    }

    /// The verdict the app should reach.
    public var expected: TwelveVoltAnalysis.Verdict {
        switch self {
        case .healthy, .newer: return .chargingNormally
        case .toppedUp: return .toppedUp
        case .weakBattery: return .suspect
        case .notCharging: return .notCharging
        case .asleepFlat: return .flat
        }
    }

    public func car(now: Date) -> FakeOBDAdapter.Car {
        var car = FakeOBDAdapter.Car()
        switch self {
        case .healthy:
            break
        case .toppedUp:
            car.aux.socPercent = 96
            car.aux.batteryVolts = 12.92
            car.aux.batteryAmps = -4.2
            car.aux.ldcVolts = 12.95
            car.aux.ldcAmps = 0
        case .weakBattery:
            car.asleep = true
            car.aux.restingVolts = 12.1
            car.aux.startDip = 2.1
            car.aux.socPercent = 58
            car.aux.batteryAmps = 24
            car.aux.ldcAmps = 41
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
            car.codes[0x7E6] = [TroubleCode(code: "P0D94", failureType: 0x92, status: 0x08, ecuHeader: 0x7E6, raw: [0x0D, 0x94, 0x92])]
            car.modules.insert(0x7E6)
        case .asleepFlat:
            car.asleep = true
            car.aux.restingVolts = 11.4
        case .newer:
            car.iccuDID = 0xE101
            car.vin = "KNAC381AFS5012345"
        }
        return car
    }

    /// How long the simulated car has been off.
    public var offFor: Double? { self == .weakBattery || self == .asleepFlat ? 8 * 3600 : nil }

    /// Earlier visits, for verdicts that need them. Only ever shown in the demo, never saved.
    public func history(now: Date, car: String) -> [TwelveVoltSnapshot] {
        guard self == .weakBattery else { return [] }
        func visit(_ daysAgo: Double, _ sample: TwelveVoltSample, _ verdict: TwelveVoltAnalysis.Verdict) -> TwelveVoltSnapshot {
            TwelveVoltSnapshot(date: now.addingTimeInterval(-daysAgo * 86400), car: car, sample: sample, rested: sample.power.isOff, verdict: verdict)
        }
        var charging = ICCU.Reading()
        charging.batteryVolts = 14.6
        charging.batteryAmps = 18
        charging.batterySocPercent = 71
        charging.ldcVolts = 14.8
        charging.ldcAmps = 33
        return [
            visit(9, TwelveVoltSample(at: now, power: .asleep, portVolts: 12.2), .low),
            visit(8.9, TwelveVoltSample(at: now, power: .ready, iccu: charging), .chargingNormally),
            visit(4, TwelveVoltSample(at: now, power: .asleep, portVolts: 12.1), .low),
        ]
    }
}
