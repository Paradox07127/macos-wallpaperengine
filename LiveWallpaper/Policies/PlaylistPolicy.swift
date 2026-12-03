import Foundation

enum PlaylistPolicy {
    /// `alignedTo` nil = rotate one interval after `lastRotation`; otherwise at the first aligned local moment after it.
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

    /// First whole minute after `date` whose local minute of day is a multiple of `rotationMinutes`.
    static func nextAlignedRotation(after date: Date, rotationMinutes: Int, calendar: Calendar) -> Date {
        // Steps in absolute minutes so skipped and repeated DST hours need no special case; midnight bounds the walk.
        var candidate = Date(timeIntervalSinceReferenceDate: (floor(date.timeIntervalSinceReferenceDate / 60) + 1) * 60)
        while SchedulePolicy.minuteOfDay(candidate, calendar: calendar) % rotationMinutes != 0 {
            candidate.addTimeInterval(60)
        }
        return candidate
    }
}
