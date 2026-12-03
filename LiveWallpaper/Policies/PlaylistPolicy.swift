import Foundation

enum PlaylistPolicy {
    static func shouldRotate(
        now: Date,
        lastRotation: Date,
        rotationMinutes: Int,
        alignedTo calendar: Calendar? = nil
    ) -> Bool {
        guard rotationMinutes > 0 else { return false }
        guard let calendar else {
            return now.timeIntervalSince(lastRotation) >= Double(rotationMinutes) * 60.0
        }
        return now >= nextAlignedRotation(after: lastRotation, rotationMinutes: rotationMinutes, calendar: calendar)
    }

    static func nextAlignedRotation(after date: Date, rotationMinutes: Int, calendar: Calendar) -> Date {
        var candidate = Date(timeIntervalSinceReferenceDate: (floor(date.timeIntervalSinceReferenceDate / 60) + 1) * 60)
        while SchedulePolicy.minuteOfDay(candidate, calendar: calendar) % rotationMinutes != 0 {
            candidate.addTimeInterval(60)
        }
        return candidate
    }
}
