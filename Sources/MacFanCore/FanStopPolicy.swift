import Foundation

public enum FanStopPolicy {
    public static let temperatureLimit = 45.0
    public static let resumeMarginCelsius = 5.0
    public static let resumeDelaySeconds: TimeInterval = 60
    public static let leaseSeconds: TimeInterval = 15
    public static let renewalSeconds: TimeInterval = 5

    public static func supported(by fans: [FanInfo]) -> Bool {
        !fans.isEmpty
            && fans.allSatisfy { fan in
                guard fan.minRPM == 0, let maximum = fan.maxRPM, maximum.isFinite, maximum > 0,
                    let actual = fan.currentRPM, (0...maximum).contains(actual),
                    let target = fan.targetRPM, (0...maximum).contains(target),
                    let mode = fan.mode, FanContestedRules.knownModeValues.contains(mode)
                else { return false }
                return true
            }
    }

    public static func cool(temperature: Double?, thermalState: String) -> Bool {
        guard let temperature else { return false }
        return thermalState == "nominal" && (20..<temperatureLimit).contains(temperature)
    }

    public static func accepts(_ command: HelperCommand, active: Bool, now: Date) -> Bool {
        (command.action == .guardedStop || (command.action == .renewGuardedStop && active))
            && command.percent == 0 && command.fanIndexes == nil && command.allowZero && command.allowDangerous
            && (0..<renewalSeconds).contains(now.timeIntervalSince(command.createdAt))
    }

    public static func leaseIsValid(elapsed: TimeInterval, wallElapsed: TimeInterval) -> Bool {
        (0..<leaseSeconds).contains(elapsed) && (0..<leaseSeconds).contains(wallElapsed)
    }

    public static func target(
        requested: Double, fans: [FanInfo], unlocked: Bool, stop: FanStopGate.Answer
    ) -> Double? {
        guard (0...100).contains(requested), !fans.isEmpty,
            fans.allSatisfy({ fan in
                guard let max = fan.maxRPM, max.isFinite, max > 0 else { return false }
                guard let min = fan.minRPM else { return true }
                return min.isFinite && min >= 0 && min <= max
            })
        else { return nil }
        let rules = FanTargetRules()
        let range = rules.manualPercentRange(fans: fans, dangerousUnlocked: unlocked)
        let floor = rules.minimumPercentFloor(fans: fans, dangerousUnlocked: false)
        if requested == 0 {
            guard unlocked, supported(by: fans) else { return floor }
            switch stop {
            case .stop: return 0
            case .keepRunning: return floor
            case .system: return nil
            }
        }
        // Never interpolate through a near-zero speed where a stationary fan may not spin up.
        let minimum = fans.contains { ($0.minRPM ?? 0) <= 0 } ? floor : range.lowerBound
        return min(max(requested, minimum), range.upperBound)
    }
}

/// Reduces the chip sensors to the one temperature that decides a stop. The
/// app and the helper both use it, so they cannot disagree on a reading.
public struct FanStopSensors {
    static let otherSensorAllowance = 15.0
    private static let minimumPreferred = 4
    private static let minimumCandidates = 8
    private static let plausible = 20.0...110.0

    private var required = Set<String>()

    public init() {}

    /// Hottest primary sensor, or the hottest remaining chip sensor minus its
    /// allowance when that is higher. Nil without enough sensors to judge.
    public static func temperature(from readings: [TemperatureReading]) -> Double? {
        guard let primary = primarySensors(in: readings) else { return nil }
        let primaryKeys = Set(primary.monitored.map(\.key))
        let others = readings.filter { TemperatureEstimator.isThermalMassCandidate($0.key) && !primaryKeys.contains($0.key) }
        guard let hottest = primary.monitored.map(\.celsius).max() else { return nil }
        return max(hottest, (others.map(\.celsius).max() ?? hottest) - otherSensorAllowance)
    }

    /// Same temperature, but nil once a sensor seen earlier in this stop is gone.
    public mutating func temperature(from readings: [TemperatureReading]) -> Double? {
        guard let primary = Self.primarySensors(in: readings), required.isSubset(of: primary.present) else { return nil }
        required.formUnion(primary.monitored.map(\.key))
        return Self.temperature(from: readings)
    }

    private static func primarySensors(
        in readings: [TemperatureReading]
    ) -> (monitored: [TemperatureReading], present: Set<String>)? {
        let preferred = TemperatureEstimator.representativeReadings(from: readings)
        if preferred.count >= minimumPreferred { return (preferred, Set(preferred.map(\.key))) }
        // Powered-down cores report values below 20°C, so they count as present here.
        let candidates = readings.filter {
            TemperatureEstimator.isThermalMassCandidate($0.key) && !TemperatureEstimator.preferredThermalMassKeys.contains($0.key)
        }
        let monitored = candidates.filter { plausible.contains($0.celsius) }
        guard monitored.count >= minimumCandidates else { return nil }
        return (monitored, Set(candidates.map(\.key)))
    }
}
