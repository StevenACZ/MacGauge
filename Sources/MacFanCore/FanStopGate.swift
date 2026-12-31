import Foundation

/// Decides when a requested 0 RPM may start again after the fan had to run.
/// Without it a reading that hovers around a limit stops and starts the fan
/// over and over.
public struct FanStopGate: Equatable, Sendable {
    public enum Answer: Equatable, Sendable {
        case stop
        /// Keep the fan at its running floor.
        case keepRunning
        /// Leave cooling to macOS.
        case system
    }

    private enum Phase: Equatable {
        case ready
        case stopped
        case running
        case protected
        case interrupted
    }

    public private(set) var answer = Answer.system
    private var phase = Phase.ready
    private var since = Date.distantPast

    public init() {}

    /// `request` is the percent asked for now and `warmerRequest` the percent
    /// it would ask for `resumeMarginCelsius` higher. `temperature` comes from
    /// `FanStopSensors`.
    public mutating func update(
        request: Double?, warmerRequest: Double?, temperature: Double?, thermalState: String, now: Date
    ) {
        guard let request else {
            interrupt(now)
            return
        }
        guard request == 0 else {
            enter(.running, answer: .keepRunning, now)
            return
        }
        guard let temperature, temperature.isFinite else {
            interrupt(now)
            return
        }
        let cool = FanStopPolicy.cool(temperature: temperature, thermalState: thermalState)
        let elapsed = now.timeIntervalSince(since)
        let rested = !(0..<FanStopPolicy.resumeDelaySeconds).contains(elapsed)
        let settled =
            rested && cool && warmerRequest == 0
            && temperature + FanStopPolicy.resumeMarginCelsius < FanStopPolicy.temperatureLimit

        switch phase {
        case .ready, .stopped:
            cool ? enter(.stopped, answer: .stop, now) : enter(.protected, answer: .system, now)
        case .running:
            if settled {
                enter(.stopped, answer: .stop, now)
            } else if thermalState != "nominal" || (rested && warmerRequest == 0 && !cool) {
                enter(.protected, answer: .system, now)
            } else {
                answer = .keepRunning
            }
        case .protected:
            settled ? enter(.stopped, answer: .stop, now) : enter(.protected, answer: .system, now)
        case .interrupted:
            if !cool {
                enter(.protected, answer: .system, now)
            } else if rested {
                enter(.stopped, answer: .stop, now)
            } else {
                answer = .system
            }
        }
    }

    /// The helper ended or refused a stop that was allowed here.
    public mutating func stopEnded(_ refusal: FanStopRefusal, now: Date) {
        enter(refusal == .temperature ? .protected : .interrupted, answer: .system, now)
    }

    private mutating func interrupt(_ now: Date) {
        if phase == .stopped { enter(.interrupted, answer: .system, now) }
        answer = .system
    }

    private mutating func enter(_ next: Phase, answer: Answer, _ now: Date) {
        if phase != next {
            phase = next
            since = now
        }
        self.answer = answer
    }
}
