import Darwin
import Foundation
import Testing

@testable import MacFanCore

private let preferredKeys = TemperatureEstimator.preferredThermalMassKeys

private func readings(_ values: [String: Double]) -> [TemperatureReading] {
    values.map { TemperatureReading(key: $0.key, type: "flt ", celsius: $0.value) }
}

private func readings(_ keys: [String], _ celsius: Double) -> [String: Double] {
    Dictionary(uniqueKeysWithValues: keys.map { ($0, celsius) })
}

private final class FakeHardware: FanStopHardware {
    var thermalState = "nominal"
    var modes: [Int: Int]
    var targets: [Int: Double]
    var sensors = readings(preferredKeys, 38)
    var modeAfterRelease = 0
    var vetoedFan: Int?
    var failingReleases = 0
    var releaseAttempts = 0

    init(fans: Int = 1) {
        modes = Dictionary(uniqueKeysWithValues: (0..<fans).map { ($0, 1) })
        targets = Dictionary(uniqueKeysWithValues: (0..<fans).map { ($0, 1200) })
    }

    var stopped: Bool { modes.contains { $0.value == 1 && targets[$0.key] == 0 } }

    func fans() throws -> [FanInfo] {
        modes.keys.sorted().map {
            FanInfo(
                index: $0, name: nil, currentRPM: targets[$0], minRPM: 0, maxRPM: 5000, targetRPM: targets[$0], mode: modes[$0],
                modeKey: nil)
        }
    }

    func temperatures() throws -> [TemperatureReading] { readings(sensors) }

    func requestStop(index: Int) throws {
        if index == vetoedFan { throw FanStopError(.firmware, "veto") }
        modes[index] = 1
        targets[index] = 0
    }

    func returnToAutomatic(index: Int) throws {
        releaseAttempts += 1
        if releaseAttempts <= failingReleases { throw MacFanError("busy") }
        if modes[index] == 3 { throw MacFanError("system mode rejects writes") }
        modes[index] = modeAfterRelease
        targets[index] = 1200
    }

    func resetForceTest() throws {}
}

private final class GuardBench {
    let hardware: FakeHardware
    var uptime: TimeInterval = 1000
    var date = Date(timeIntervalSinceReferenceDate: 0)
    var recoveryMark = false
    var checking = false
    var waits = 0
    private(set) var stopGuard: FanStopGuard!

    init(_ hardware: FakeHardware = FakeHardware()) {
        self.hardware = hardware
        stopGuard = FanStopGuard(
            hardware: hardware,
            environment: .init(
                uptime: { [unowned self] in uptime },
                date: { [unowned self] in date },
                setRecoveryMark: { [unowned self] in
                    recoveryMark = $0
                    return true
                },
                setChecking: { [unowned self] in checking = $0 },
                released: {},
                wait: { [unowned self] _ in waits += 1 }
            ))
    }

    func send(_ action: HelperAction = .guardedStop) throws {
        try stopGuard.handle(HelperCommand(action: action, percent: 0, allowDangerous: true, allowZero: true, createdAt: date))
    }

    func advance(_ seconds: TimeInterval = 1, asleep: Bool = false) {
        date += seconds
        if !asleep { uptime += seconds }
        if checking { stopGuard.check() }
    }

    func refusal(_ action: HelperAction = .guardedStop) -> FanStopRefusal? {
        do {
            try send(action)
            return nil
        } catch {
            return (error as? FanStopError)?.refusal
        }
    }
}

@Test func guardStopsRenewsAndReleasesWithoutRenewal() throws {
    let bench = GuardBench(FakeHardware(fans: 2))
    try bench.send()
    #expect(bench.hardware.stopped && bench.recoveryMark && bench.checking)
    for _ in 0..<30 {
        bench.advance(5)
        try bench.send(.renewGuardedStop)
    }
    #expect(bench.hardware.stopped)
    for _ in 0..<15 { bench.advance() }
    #expect(!bench.hardware.stopped && !bench.recoveryMark && !bench.checking && !bench.stopGuard.isActive)
    #expect(bench.refusal(.renewGuardedStop) == .interrupted)
}

@Test func terminationReleasesAStoppedFanBeforeExiting() throws {
    let bench = GuardBench()
    try bench.send()
    bench.hardware.failingReleases = 2
    var stoppedAtExit: Bool?
    bench.stopGuard.terminate { stoppedAtExit = bench.hardware.stopped }
    #expect(stoppedAtExit == false)
    #expect(!bench.recoveryMark)
    #expect(bench.waits == 2)
}

@Test func terminationStillExitsWhenTheHandoffKeepsFailing() throws {
    let bench = GuardBench()
    try bench.send()
    bench.hardware.failingReleases = .max
    var exits = 0
    bench.stopGuard.terminate { exits += 1 }
    #expect(exits == 1)
    #expect(bench.recoveryMark)
    let relaunched = GuardBench(bench.hardware)
    bench.hardware.failingReleases = 0
    relaunched.stopGuard.recover()
    #expect(!bench.hardware.stopped && !relaunched.stopGuard.isActive)
}

@Test func terminationWithoutAStopLeavesManualSpeedsAlone() {
    let bench = GuardBench()
    var exits = 0
    bench.stopGuard.terminate { exits += 1 }
    #expect(exits == 1)
    #expect(bench.hardware.modes == [0: 1])
    #expect(bench.hardware.releaseAttempts == 0)
}

@Test func terminationSignalRunsTheHandlerInsteadOfEndingTheProcess() {
    let handled = DispatchSemaphore(value: 0)
    let signal = TerminationSignal(SIGUSR2, queue: DispatchQueue(label: "termination-signal-test")) { handled.signal() }
    kill(getpid(), SIGUSR2)
    withExtendedLifetime(signal) { #expect(handled.wait(timeout: .now() + 5) == .success) }
}

@Test func releaseAcceptsSystemModeAndLetsTheCurveContinue() throws {
    let bench = GuardBench()
    bench.hardware.modeAfterRelease = 3
    try bench.send()
    #expect(bench.stopGuard.release())
    #expect(!bench.stopGuard.isActive && !bench.recoveryMark)
    try bench.send()
    #expect(bench.hardware.stopped)
}

@Test func reclaimedFanInSystemModeIsNotHeldByRejectedWrites() throws {
    let bench = GuardBench(FakeHardware(fans: 2))
    try bench.send()
    bench.hardware.modes[0] = 3
    bench.advance()
    #expect(!bench.stopGuard.isActive && !bench.hardware.stopped)
    #expect(bench.refusal(.renewGuardedStop) == .interrupted)
}

@Test func releaseIsNotConfirmedWhileAnyFanStaysManual() throws {
    let bench = GuardBench(FakeHardware(fans: 2))
    try bench.send()
    bench.hardware.failingReleases = 1
    #expect(!bench.stopGuard.release())
    #expect(bench.stopGuard.isActive && bench.checking && bench.recoveryMark)
    bench.advance()
    #expect(!bench.stopGuard.isActive && !bench.hardware.stopped)
}

@Test func guardRefusesToWatchASingleSensor() {
    let bench = GuardBench()
    bench.hardware.sensors = ["Tg05": 40, "Tp09": 95]
    #expect(bench.refusal() == .interrupted)
    bench.hardware.sensors = ["Tg05": 40]
    #expect(bench.refusal() == .interrupted)
    #expect(!bench.hardware.stopped)
}

@Test func guardWatchesTheRestOfTheChipToo() throws {
    let bench = GuardBench()
    bench.hardware.sensors["Tp09"] = 95
    #expect(bench.refusal() == .temperature)
    bench.hardware.sensors["Tp09"] = 59
    try bench.send()
    #expect(bench.hardware.stopped)
    bench.hardware.sensors["Tp09"] = 60
    bench.advance()
    #expect(!bench.hardware.stopped)
    #expect(bench.refusal(.renewGuardedStop) == .temperature)
}

@Test func stopTemperatureNeedsEnoughSensorsAndToleratesPoweredDownCores() {
    let cores = (0..<9).map { "Tp0\($0)" }
    #expect(FanStopSensors.temperature(from: readings(readings(Array(preferredKeys.prefix(3)), 38))) == nil)
    #expect(FanStopSensors.temperature(from: readings(readings(Array(preferredKeys.prefix(4)), 38))) == 38)
    #expect(FanStopSensors.temperature(from: readings(readings(Array(cores.prefix(7)), 38))) == nil)
    var values = readings(cores, 41)
    values["Tp00"] = -4
    #expect(FanStopSensors.temperature(from: readings(values)) == 41)
    values["Tp01"] = 120
    #expect(FanStopSensors.temperature(from: readings(values)) == nil)
    values["Tp0a"] = 41
    #expect(FanStopSensors.temperature(from: readings(values)) == 105)
}

@Test func guardReleasesWhenAWatchedSensorDisappears() throws {
    let bench = GuardBench()
    try bench.send()
    bench.hardware.sensors[preferredKeys[0]] = nil
    bench.advance()
    #expect(!bench.hardware.stopped)

    let fallback = GuardBench()
    fallback.hardware.sensors = readings((0..<10).map { "Tp0\($0)" }, 38)
    try fallback.send()
    fallback.hardware.sensors["Tp00"] = -4
    fallback.advance()
    #expect(fallback.hardware.stopped)
    fallback.hardware.sensors["Tp01"] = nil
    fallback.advance()
    #expect(!fallback.hardware.stopped)
}

@Test func firmwareVetoIsReportedAndReleasesEveryFan() {
    let bench = GuardBench(FakeHardware(fans: 2))
    bench.hardware.vetoedFan = 1
    #expect(bench.refusal() == .firmware)
    #expect(!bench.hardware.stopped && !bench.stopGuard.isActive)
}

@Test func sleepAndClockChangesInterruptTheStop() throws {
    for (seconds, asleep) in [(3600.0, true), (-60.0, false)] {
        let bench = GuardBench()
        try bench.send()
        bench.advance(seconds, asleep: asleep)
        #expect(!bench.hardware.stopped)
        #expect(bench.refusal(.renewGuardedStop) == .interrupted)
    }
}

@Test func refusalReachesTheAppInTheResponse() throws {
    let response = HelperResponse(id: "a", ok: false, message: "hot", stopRefusal: .temperature)
    let decoded = try JSONDecoder().decode(HelperResponse.self, from: JSONEncoder().encode(response))
    #expect(decoded.stopRefusal == .temperature)
}

/// Manual 0% for half an hour with the real gate, sensor rule and guard. Only
/// the app's smoothed sample misses the spike, as in the reported failure.
@Test func shortSpikeInOneSensorOnlyPausesTheStop() throws {
    for (sensorCount, spike, seconds) in [(16, 46.0, 1), (16, 60.0, 3), (4, 55.0, 2)] {
        let bench = GuardBench()
        let keys = Array(preferredKeys.prefix(sensorCount))
        bench.hardware.sensors = readings(keys, 38)
        var gate = FanStopGate()
        var held = false
        var lastRenewal = 0
        var stoppedSeconds = 0
        for second in 1...1800 {
            bench.hardware.sensors[keys[0]] = (12..<12 + seconds).contains(second) ? spike : 38
            bench.advance()
            gate.update(request: 0, warmerRequest: 0, temperature: 38, thermalState: "nominal", now: bench.date)
            if gate.answer == .stop, !held || second - lastRenewal >= 5 {
                do {
                    try bench.send(held ? .renewGuardedStop : .guardedStop)
                    held = true
                    lastRenewal = second
                } catch {
                    held = false
                    gate.stopEnded((error as? FanStopError)?.refusal ?? .interrupted, now: bench.date)
                }
            }
            if bench.hardware.stopped { stoppedSeconds += 1 }
        }
        #expect(bench.hardware.stopped)
        #expect(stoppedSeconds >= 1800 - 70)
    }
}
