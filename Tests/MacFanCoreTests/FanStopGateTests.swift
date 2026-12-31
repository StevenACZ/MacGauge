import Foundation
import Testing

@testable import MacFanCore

private struct GateBench {
    var gate = FanStopGate()
    var clock = Date(timeIntervalSinceReferenceDate: 0)
    let curve: FanCurve

    init(_ points: [(Double, Double)] = [(20, 0), (90, 0)]) throws {
        curve = try FanCurve(points: points)
    }

    mutating func step(
        _ temperature: Double?, hottest: Double? = nil, _ state: String = "nominal", after seconds: TimeInterval = 1
    ) -> FanStopGate.Answer {
        clock += seconds
        gate.update(
            request: temperature.map(curve.percent), warmerRequest: temperature.map { curve.percent(for: $0 + 5) },
            temperature: hottest ?? temperature, thermalState: state, now: clock)
        return gate.answer
    }
}

/// Feeds ten minutes of one-second samples and counts how often the fan stops.
private func stops(points: [(Double, Double)], sample: (Int, Bool) -> Double) throws -> Int {
    var bench = try GateBench(points)
    var stopped = false
    var count = 0
    for second in 0..<600 {
        let next = bench.step(sample(second, stopped)) == .stop
        if next, !stopped { count += 1 }
        stopped = next
    }
    return count
}

private let edgeCurve: [(Double, Double)] = [(38, 0), (60, 50), (80, 80)]

@Test func gateDoesNotCycleWhenASensorHoversAtTheCurveEdge() throws {
    #expect(try stops(points: edgeCurve) { second, _ in second % 10 < 5 ? 37 : 39 } <= 1)
}

@Test func gateLimitsCyclingWhenStoppingWarmsTheMac() throws {
    for noise in [0, 0.5] {
        var temperature = 38.0
        let count = try stops(points: edgeCurve) { second, stopped in
            temperature += ((stopped ? 42 : 34) - temperature) / 60
            return temperature + (second.isMultiple(of: 2) ? noise : -noise)
        }
        // It cycled 50 to 78 times in these ten minutes without the gate.
        #expect(count <= 4)
    }
}

@Test func gateKeepsTheFanTurningUntilTheCurveIsClearlyAtZero() throws {
    var bench = try GateBench(edgeCurve)
    #expect(bench.step(37) == .stop)
    #expect(bench.step(39) == .keepRunning)
    #expect(bench.step(32) == .keepRunning)
    #expect(bench.step(34, after: 60) == .keepRunning)
    #expect(bench.step(33) == .stop)
}

@Test func gateWaitsForACoolerReadingAfterProtection() throws {
    var bench = try GateBench()
    #expect(bench.step(44) == .stop)
    #expect(bench.step(45) == .system)
    #expect(bench.step(39) == .system)
    #expect(bench.step(44, after: 60) == .system)
    #expect(bench.step(40) == .system)
    #expect(bench.step(39.9) == .stop)
    #expect(bench.step(44) == .stop)
    #expect(bench.step(35, "fair") == .system)
    #expect(bench.step(42, after: 60) == .system)
    #expect(bench.step(35) == .stop)
    #expect(bench.step(35, hottest: 46) == .system)
}

@Test func gateRetriesAStopEndedByAMissingReadingOrTheHelper() throws {
    var bench = try GateBench()
    #expect(bench.step(42) == .stop)
    #expect(bench.step(nil) == .system)
    #expect(bench.step(42) == .system)
    #expect(bench.step(42, after: 60) == .stop)
    bench.gate.stopEnded(.interrupted, now: bench.clock)
    #expect(bench.step(42, after: 59) == .system)
    #expect(bench.step(42) == .stop)
    bench.gate.stopEnded(.temperature, now: bench.clock)
    #expect(bench.step(42, after: 60) == .system)
    #expect(bench.step(39) == .stop)
}

@Test func gateSurvivesAClockSetBackwards() throws {
    var bench = try GateBench()
    #expect(bench.step(35) == .stop)
    bench.gate.stopEnded(.interrupted, now: bench.clock)
    #expect(bench.step(35, after: -7200) == .stop)
}

@Test func missingReadingDoesNotShortenTheCurveMargin() throws {
    var bench = try GateBench(edgeCurve)
    #expect(bench.step(39) == .keepRunning)
    #expect(bench.step(nil) == .system)
    #expect(bench.step(37, after: 120) == .keepRunning)
}
