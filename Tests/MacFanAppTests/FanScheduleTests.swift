import Combine
import XCTest

@testable import MacFanApp
@testable import MacFanCore

@MainActor
final class FanScheduleTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func time(_ hour: Int, _ minute: Int = 0) -> Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval(hour * 3600 + minute * 60))
    }

    func testDayAndOvernightBoundaries() {
        let day = FanSchedule(enabled: true, manualStart: 8 * 60, curveStart: 22 * 60)
        let night = FanSchedule(enabled: true)
        let boundaries: [(Int, Int, FanControlMode)] = [
            (0, 0, .curve), (7, 59, .curve), (8, 0, .manual), (21, 59, .manual), (22, 0, .curve), (23, 59, .curve),
        ]
        for (hour, minute, expected) in boundaries {
            let date = time(hour, minute)
            XCTAssertEqual(day.mode(at: date, calendar: utc), expected)
            XCTAssertEqual(night.mode(at: date, calendar: utc), expected == .manual ? .curve : .manual)
        }
    }

    func testDisabledAndInvalidSchedulesAreInert() {
        for schedule in [
            FanSchedule(), FanSchedule(enabled: true, manualStart: 120, curveStart: 120),
            FanSchedule(enabled: true, manualStart: -1), FanSchedule(enabled: true, curveStart: 1440),
        ] {
            XCTAssertNil(schedule.mode(at: time(8), calendar: utc))
        }
    }

    func testLocalTimeAndMissedTransition() {
        var west = utc
        west.timeZone = TimeZone(secondsFromGMT: -5 * 3600)!
        let schedule = FanSchedule(enabled: true)
        XCTAssertEqual(schedule.mode(at: time(9), calendar: utc), .curve)
        XCTAssertEqual(schedule.mode(at: time(9), calendar: west), .manual)
        XCTAssertEqual(schedule.mode(at: time(15), calendar: west), .curve)
    }

    func testSchedulePersistsManualOverrideAndRestoreDisableIt() throws {
        let domain = "FanScheduleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(store.fanSchedule.enabled)
        store.fanSchedule = FanSchedule(enabled: true)
        let model = AppModel(defaults: defaults)
        XCTAssertEqual(model.settings.fanSchedule, store.fanSchedule)
        model.checkSchedule(at: time(8), calendar: utc)
        XCTAssertEqual(model.settings.controlMode, .curve)
        model.checkSchedule(at: time(23), calendar: utc)
        XCTAssertEqual(model.settings.controlMode, .manual)
        model.selectMode(.curve)
        model.checkSchedule(at: time(23), calendar: utc)
        XCTAssertEqual(model.settings.controlMode, .curve)
        XCTAssertFalse(AppSettingsStore(defaults: defaults).fanSchedule.enabled)
        model.settings.fanSchedule.enabled = true
        model.restoreAutomatic()
        XCTAssertFalse(model.settings.fanSchedule.enabled)
    }

    func testTimerFollowsTheClockWithoutAUserAction() async throws {
        let domain = "FanScheduleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let calendar = Calendar.autoupdatingCurrent
        let morning = try XCTUnwrap(calendar.date(bySettingHour: 8, minute: 0, second: 0, of: Date()))
        let evening = try XCTUnwrap(calendar.date(bySettingHour: 22, minute: 0, second: 0, of: Date()))
        var clock = morning
        let model = AppModel(defaults: defaults, now: { clock })
        let switched = expectation(description: "Clock entered curve and returned to manual")
        let subscription = model.settings.$controlMode.dropFirst().prefix(2).collect().sink { modes in
            XCTAssertEqual(modes, [.curve, .manual])
            switched.fulfill()
        }
        let advance = model.settings.$controlMode.dropFirst().sink { mode in
            if mode == .curve { clock = evening }
        }
        model.settings.fanSchedule.enabled = true
        await fulfillment(of: [switched], timeout: 5)
        advance.cancel()
        subscription.cancel()
        XCTAssertFalse(model.helperReady)
    }

    func testScheduleRetriesBoundaryWhenBusy() throws {
        let domain = "FanScheduleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = AppModel(defaults: defaults)
        model.settings.fanSchedule.enabled = true
        model.isWriting = true
        model.checkSchedule(at: time(8), calendar: utc)
        XCTAssertEqual(model.settings.controlMode, .manual)
        model.isWriting = false
        model.checkSchedule(at: time(8, 1), calendar: utc)
        XCTAssertEqual(model.settings.controlMode, .curve)
    }

    func testCurveChangesWithClockThermalGuardLockAndFanFloor() throws {
        var clock = time(8)
        let domain = "FanScheduleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = AppModel(defaults: defaults, now: { clock })
        model.settings.fanSchedule.enabled = true
        model.settings.curvePoints = [
            CurvePoint(temperatureCelsius: 50, percent: 0), CurvePoint(temperatureCelsius: 70, percent: 60),
        ]
        func sample(_ celsius: Double?, minimum: Double = 0) {
            let fan = FanInfo(
                index: 0, name: nil, currentRPM: minimum, minRPM: minimum, maxRPM: 5000, targetRPM: minimum, mode: 1, modeKey: "F0Md"
            )
            model.monitor.publish(
                FanSnapshot(
                    thermalState: "nominal", temperatureCelsius: celsius, stopTemperatureCelsius: celsius, fans: [fan], updatedAt: Date()))
        }
        sample(38)
        model.checkSchedule(at: time(8), calendar: utc)
        XCTAssertEqual(model.settings.controlMode, .curve)
        XCTAssertEqual(model.curveTargetRPM, 1000)
        model.setDangerousRangesUnlocked(true)
        XCTAssertEqual(model.curveTargetRPM, 0)
        sample(44.99)
        XCTAssertEqual(model.curveTargetRPM, 0)
        sample(45)
        XCTAssertTrue(model.stopProtected)
        XCTAssertNil(model.curveTargetRPM)
        sample(44)
        XCTAssertTrue(model.stopProtected)
        XCTAssertNil(model.curveTargetRPM)
        sample(39)
        XCTAssertTrue(model.stopProtected)
        clock += 60
        sample(39)
        XCTAssertEqual(model.curveTargetRPM, 0)
        sample(nil)
        XCTAssertNil(model.curveTargetRPM)
        sample(60)
        XCTAssertEqual(model.curveTargetRPM, 1500)
        sample(35, minimum: 1300)
        XCTAssertFalse(model.supportsStop)
        XCTAssertEqual(model.curveTargetRPM, 1300)
        sample(35)
        model.setDangerousRangesUnlocked(false)
        XCTAssertEqual(model.curveTargetRPM, 1000)
        XCTAssertFalse(model.helperReady)
    }
    func testStopFailuresRetryUnlessTheFirmwareRefuses() throws {
        let domain = "FanScheduleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var clock = time(23)
        let model = AppModel(defaults: defaults, now: { clock })
        model.setDangerousRangesUnlocked(true)
        XCTAssertTrue(model.monitor.readsStopTemperature)
        let fan = FanInfo(index: 0, name: nil, currentRPM: 0, minRPM: 0, maxRPM: 5000, targetRPM: 0, mode: 1, modeKey: "F0Md")
        func sample(hottest: Double = 38) {
            model.monitor.publish(
                FanSnapshot(thermalState: "nominal", temperatureCelsius: 38, stopTemperatureCelsius: hottest, fans: [fan]))
        }
        sample()
        model.settings.manualPercent = 0
        XCTAssertEqual(model.manualTargetRPM, 0)
        XCTAssertFalse(model.stopProtected)

        let failures: [Error] = [
            HelperResponseError(message: "expired", stopRefusal: .interrupted),
            HelperResponseError(message: "hot", stopRefusal: .temperature),
            MacFanError("no reply"),
        ]
        for failure in failures {
            model.stopFailed(failure)
            XCTAssertFalse(model.stopDeclined)
            XCTAssertTrue(model.stopProtected)
            clock += 59
            sample()
            XCTAssertTrue(model.stopProtected)
            clock += 1
            sample()
            XCTAssertFalse(model.stopProtected)
        }

        sample(hottest: 46)
        XCTAssertTrue(model.stopProtected)
        clock += 60
        sample()
        XCTAssertFalse(model.stopProtected)

        model.stopFailed(HelperResponseError(message: "veto", stopRefusal: .firmware))
        XCTAssertTrue(model.stopDeclined)
        clock += 3600
        sample()
        XCTAssertTrue(model.stopDeclined)
    }

    func testCurveEdgeKeepsTheFanAtItsFloorAndModeChangesStartOver() throws {
        let domain = "FanScheduleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var clock = time(8)
        let model = AppModel(defaults: defaults, now: { clock })
        model.setDangerousRangesUnlocked(true)
        model.settings.curvePoints = [
            CurvePoint(temperatureCelsius: 38, percent: 0), CurvePoint(temperatureCelsius: 60, percent: 50),
        ]
        model.selectMode(.curve)
        func target(_ celsius: Double) -> Double? {
            let fan = FanInfo(index: 0, name: nil, currentRPM: 900, minRPM: 0, maxRPM: 5000, targetRPM: 900, mode: 1, modeKey: "F0Md")
            model.monitor.publish(
                FanSnapshot(thermalState: "nominal", temperatureCelsius: celsius, stopTemperatureCelsius: celsius, fans: [fan]))
            return model.curveTargetRPM
        }
        XCTAssertEqual(target(37), 0)
        for _ in 0..<60 {
            clock += 5
            XCTAssertEqual(target(39), 1000)
            clock += 5
            XCTAssertEqual(target(37), 1000)
        }
        XCTAssertEqual(target(32.5), 0)
        XCTAssertEqual(target(39), 1000)
        XCTAssertEqual(target(37), 1000)
        model.selectMode(.manual)
        model.selectMode(.curve)
        XCTAssertEqual(model.curveTargetRPM, 0)
    }
}
