import Foundation
import Testing

@testable import MacFanCore

private func stopFan(
    index: Int = 0, minimum: Double? = 0, maximum: Double? = 5000, current: Double? = 1200, target: Double? = 1200, mode: Int? = 1
) -> FanInfo {
    FanInfo(index: index, name: nil, currentRPM: current, minRPM: minimum, maxRPM: maximum, targetRPM: target, mode: mode, modeKey: nil)
}

@Test func fanStopNeedsPositiveCapabilityFromEveryFan() {
    let good = stopFan()
    #expect(FanStopPolicy.supported(by: [good, stopFan(index: 1, current: 0, target: 0, mode: 0)]))
    #expect(FanStopPolicy.supported(by: [stopFan(mode: 3)]))
    #expect(!FanStopPolicy.supported(by: []))
    for invalid in [
        stopFan(minimum: 1000), stopFan(minimum: nil), stopFan(minimum: -1), stopFan(maximum: nil), stopFan(maximum: 0),
        stopFan(maximum: .infinity), stopFan(current: .nan), stopFan(current: nil), stopFan(target: nil), stopFan(mode: nil),
        stopFan(mode: 2), stopFan(target: 5500),
    ] {
        #expect(!FanStopPolicy.supported(by: [good, invalid]))
    }
}

@Test func zeroOnlyInCoolNominalStateWithUnlock() {
    func target(_ temperature: Double?, _ state: String = "nominal", unlocked: Bool = true) -> Double? {
        var gate = FanStopGate()
        gate.update(request: 0, warmerRequest: 0, temperature: temperature, thermalState: state, now: Date())
        return FanStopPolicy.target(requested: 0, fans: [stopFan()], unlocked: unlocked, stop: gate.answer)
    }

    #expect(target(35) == 0)
    #expect(target(44.99) == 0)
    #expect(target(35, unlocked: false) == 20)
    for temperature: Double? in [nil, .nan, .infinity, -.infinity, 0, 19.9, 45, 90] {
        #expect(target(temperature) == nil)
    }
    for state in ["fair", "serious", "critical", "unknown"] {
        #expect(target(35, state) == nil)
    }
}

@Test func nonzeroTargetsRespectSpinUpFloorAndHardwareLimits() {
    func target(_ value: Double, _ fans: [FanInfo]) -> Double? {
        FanStopPolicy.target(requested: value, fans: fans, unlocked: true, stop: .stop)
    }

    #expect(target(0.01, [stopFan()]) == 20)
    #expect(target(0, [stopFan(), stopFan(index: 1, minimum: 1500)]) == 30)
    #expect(target(0, [stopFan(minimum: 1000, maximum: 4900)]) == 1000.0 / 4900.0 * 100)
    #expect(target(0, [stopFan(minimum: nil)]) == 20)
    #expect(target(0, [stopFan(maximum: nil)]) == nil)
    #expect(target(0, []) == nil)
    #expect(target(-1, [stopFan()]) == nil)
    #expect(target(.nan, [stopFan()]) == nil)
    #expect(target(40, [stopFan()]) == 40)
    for answer: FanStopGate.Answer in [.stop, .keepRunning, .system] {
        #expect(FanStopPolicy.target(requested: 100, fans: [stopFan()], unlocked: true, stop: answer) == 100)
    }
    #expect(FanStopPolicy.target(requested: 0, fans: [stopFan()], unlocked: true, stop: .keepRunning) == 20)
}

@Test func stopExpiresAcrossSleepClockResetAndMissedRenewal() {
    #expect(FanStopPolicy.leaseIsValid(elapsed: 5, wallElapsed: 5))
    #expect(!FanStopPolicy.leaseIsValid(elapsed: 5, wallElapsed: 15))
    #expect(!FanStopPolicy.leaseIsValid(elapsed: 15, wallElapsed: 5))
    #expect(!FanStopPolicy.leaseIsValid(elapsed: 1, wallElapsed: -1))
}

@Test func stopCannotBeRenewedByPingLegacyWriteStaleOrPartialRequest() throws {
    let now = Date()
    var command = HelperCommand(action: .guardedStop, percent: 0, allowDangerous: true, allowZero: true, createdAt: now)
    #expect(FanStopPolicy.accepts(command, active: false, now: now))
    #expect(!FanStopPolicy.accepts(command, active: false, now: now.addingTimeInterval(5)))
    #expect(!FanStopPolicy.accepts(command, active: false, now: now.addingTimeInterval(-1)))
    command.action = .renewGuardedStop
    let copy = try JSONDecoder().decode(HelperCommand.self, from: JSONEncoder().encode(command))
    #expect(FanStopPolicy.accepts(copy, active: true, now: now.addingTimeInterval(1)))
    #expect(!FanStopPolicy.accepts(command, active: false, now: now))
    for action: HelperAction in [.ping, .setPercent, .disarmWatchdog] {
        command.action = action
        #expect(!FanStopPolicy.accepts(command, active: true, now: now))
    }
    command.action = .guardedStop
    command.allowZero = false
    #expect(!FanStopPolicy.accepts(command, active: false, now: now))
    command.allowZero = true
    command.allowDangerous = false
    #expect(!FanStopPolicy.accepts(command, active: false, now: now))
    command.allowDangerous = true
    command.fanIndexes = [0]
    #expect(!FanStopPolicy.accepts(command, active: false, now: now))
}
