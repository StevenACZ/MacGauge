import Foundation

public enum FanStopRefusal: String, Codable, Sendable {
    /// The firmware or macOS rejected the write.
    case firmware
    /// A sensor or the thermal state is too warm.
    case temperature
    /// Anything that can pass by itself: sleep, a missing reading, a late renewal.
    case interrupted
}

public struct FanStopError: LocalizedError, Sendable {
    public let refusal: FanStopRefusal
    public let message: String

    public init(_ refusal: FanStopRefusal, _ message: String) {
        self.refusal = refusal
        self.message = message
    }

    public var errorDescription: String? { message }
}

public protocol FanStopHardware: AnyObject {
    var thermalState: String { get }
    func fans() throws -> [FanInfo]
    func temperatures() throws -> [TemperatureReading]
    func requestStop(index: Int) throws
    func returnToAutomatic(index: Int) throws
    func resetForceTest() throws
}

/// Owns a 0 RPM target from the request until macOS has the fans back. Not
/// thread safe: the helper calls it only from its command queue.
public final class FanStopGuard {
    public struct Environment {
        var uptime: () -> TimeInterval
        var date: () -> Date
        /// Persists that a stop is in progress, for a helper that dies during it.
        var setRecoveryMark: (Bool) -> Bool
        /// Starts or ends the one second `check()` calls.
        var setChecking: (Bool) -> Void
        var released: () -> Void
        var wait: (TimeInterval) -> Void

        public init(
            uptime: @escaping () -> TimeInterval, date: @escaping () -> Date, setRecoveryMark: @escaping (Bool) -> Bool,
            setChecking: @escaping (Bool) -> Void, released: @escaping () -> Void, wait: @escaping (TimeInterval) -> Void
        ) {
            self.uptime = uptime
            self.date = date
            self.setRecoveryMark = setRecoveryMark
            self.setChecking = setChecking
            self.released = released
            self.wait = wait
        }
    }

    public static let terminationAttempts = 6

    /// True from the request until macOS has every fan back.
    public private(set) var isActive = false
    /// False while active means the handoff to macOS still has to be retried.
    public var isStopped: Bool { lastRenewal != nil }
    private let hardware: FanStopHardware
    private let environment: Environment
    private var lastRenewal: (uptime: TimeInterval, date: Date)?
    private var sensors = FanStopSensors()
    private var lastRefusal: FanStopRefusal?

    public init(hardware: FanStopHardware, environment: Environment) {
        self.hardware = hardware
        self.environment = environment
    }

    /// Releases a stop left behind by a previous helper process.
    public func recover() {
        activate()
        release()
    }

    public func handle(_ command: HelperCommand) throws {
        guard FanStopPolicy.accepts(command, active: isActive, now: environment.date()) else {
            let refusal = command.action == .renewGuardedStop ? lastRefusal : nil
            throw FanStopError(refusal ?? .interrupted, "Invalid or expired fan stop request.")
        }
        do {
            if !isActive { try begin() }
            try verify()
            lastRenewal = (environment.uptime(), environment.date())
        } catch {
            if isActive { release() }
            throw error
        }
    }

    public func check() {
        guard isActive else { return }
        do {
            try verify()
        } catch {
            if lastRenewal != nil { lastRefusal = (error as? FanStopError)?.refusal }
            release()
        }
    }

    /// True once every fan reports a mode other than manual.
    @discardableResult
    public func release() -> Bool {
        lastRenewal = nil
        guard restoreAutomatic() else { return false }
        isActive = false
        sensors = FanStopSensors()
        environment.setChecking(false)
        _ = environment.setRecoveryMark(false)
        environment.released()
        return true
    }

    /// Hands the fans back before the process ends. launchd may not start the
    /// helper again, so nothing else would watch a stopped fan.
    public func terminate(exit: () -> Void) {
        for attempt in 0..<Self.terminationAttempts where isActive {
            if attempt > 0 { environment.wait(0.5) }
            release()
        }
        exit()
    }

    private func activate() {
        isActive = true
        environment.setChecking(true)
    }

    private func begin() throws {
        let fans = try hardware.fans()
        guard FanStopPolicy.supported(by: fans) else { throw FanStopError(.interrupted, "Fan stop unavailable.") }
        lastRefusal = nil
        activate()
        guard environment.setRecoveryMark(true) else {
            throw FanStopError(.interrupted, "Fan stop recovery could not be saved.")
        }
        try verifyTemperature()
        try hardware.resetForceTest()
        for fan in fans {
            try verifyTemperature()
            try hardware.requestStop(index: fan.index)
        }
        lastRenewal = (environment.uptime(), environment.date())
    }

    private func verify() throws {
        guard let lastRenewal,
            FanStopPolicy.leaseIsValid(
                elapsed: environment.uptime() - lastRenewal.uptime,
                wallElapsed: environment.date().timeIntervalSince(lastRenewal.date)
            )
        else { throw FanStopError(.interrupted, "Fan stop expired.") }
        let fans = try hardware.fans()
        guard FanStopPolicy.supported(by: fans),
            fans.allSatisfy({ $0.mode == FanContestedRules.manualModeValue && $0.targetRPM == 0 })
        else { throw FanStopError(.interrupted, "Fan control was lost during the stop.") }
        try verifyTemperature()
    }

    private func verifyTemperature() throws {
        guard let temperature = sensors.temperature(from: try hardware.temperatures()) else {
            throw FanStopError(.interrupted, "Fan stop needs more temperature sensors.")
        }
        guard FanStopPolicy.cool(temperature: temperature, thermalState: hardware.thermalState) else {
            throw FanStopError(.temperature, "Fan stop blocked by thermal protection.")
        }
    }

    // macOS can take a fan back in system mode and reject writes there, so
    // only the mode read afterwards counts.
    private func restoreAutomatic() -> Bool {
        guard let fans = try? hardware.fans() else { return false }
        for fan in fans where fan.mode == nil || fan.mode == FanContestedRules.manualModeValue {
            try? hardware.returnToAutomatic(index: fan.index)
        }
        guard (try? hardware.resetForceTest()) != nil, let result = try? hardware.fans(), !result.isEmpty else { return false }
        return result.allSatisfy { fan in fan.mode.map { $0 != FanContestedRules.manualModeValue } ?? false }
    }
}

/// Runs a handler on a queue instead of letting the signal end the process.
public final class TerminationSignal {
    private let source: DispatchSourceSignal

    public init(_ number: Int32 = SIGTERM, queue: DispatchQueue, handler: @escaping () -> Void) {
        signal(number, SIG_IGN)
        source = DispatchSource.makeSignalSource(signal: number, queue: queue)
        source.setEventHandler(handler: handler)
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
