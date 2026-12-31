import Foundation

struct FanSchedule: Codable, Equatable {
    var enabled = false
    var manualStart = 22 * 60
    var curveStart = 8 * 60

    var valid: Bool {
        (0..<1440).contains(manualStart) && (0..<1440).contains(curveStart) && manualStart != curveStart
    }

    func mode(at date: Date, calendar: Calendar = .autoupdatingCurrent) -> FanControlMode? {
        guard enabled, valid else { return nil }
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        let manual =
            manualStart < curveStart
            ? minute >= manualStart && minute < curveStart
            : minute >= manualStart || minute < curveStart
        return manual ? .manual : .curve
    }
}
