import Foundation

/// Pure policy helpers for memory importance levels and temporary (`low`) expiration dates.
public enum MemoryImportancePolicy {
    public static let allowedRetentionDays: [Int] = [7, 14, 30, 60, 90]
    public static let defaultRetentionDays: Int = 30

    /// Returns the value in `allowedRetentionDays` closest to `days`.
    public static func clampRetentionDays(_ days: Int) -> Int {
        guard let first = allowedRetentionDays.first,
              let last = allowedRetentionDays.last else {
            return defaultRetentionDays
        }
        let bounded = min(max(days, first), last)
        return allowedRetentionDays.min { lhs, rhs in
            abs(lhs - bounded) < abs(rhs - bounded)
        } ?? defaultRetentionDays
    }

    /// Computes an expiration date string (`yyyy-MM-dd`, Gregorian, `en_US_POSIX`) by adding `retentionDays` to `date`.
    public static func expiresString(
        from date: Date,
        retentionDays: Int = defaultRetentionDays,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let targetDate = calendar.date(byAdding: .day, value: retentionDays, to: date) ?? date

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: targetDate)
    }

    /// Applies `importance` to `note`: writes `expires = now + retentionDays` for `.low`, and removes `expires` otherwise.
    public static func applying(
        _ importance: MemoryImportance,
        to note: MemoryNote,
        now: Date,
        retentionDays: Int = defaultRetentionDays,
        timeZone: TimeZone = .current
    ) -> MemoryNote {
        var updated = note
        updated.importance = importance
        if importance == .low {
            updated.expires = expiresString(from: now, retentionDays: retentionDays, timeZone: timeZone)
        } else {
            updated.expires = nil
        }
        return updated
    }

    /// Extends `expires` on a `.low` memory to the later of its existing valid date and `now + retentionDays`.
    /// Non-`.low` memories are returned unchanged.
    public static func extendingExpiry(
        of note: MemoryNote,
        now: Date,
        retentionDays: Int = defaultRetentionDays,
        timeZone: TimeZone = .current
    ) -> MemoryNote {
        guard note.importance == .low else {
            return note
        }
        let candidate = expiresString(from: now, retentionDays: retentionDays, timeZone: timeZone)
        var updated = note
        if let existing = note.expires.flatMap(canonicalDateString), existing > candidate {
            updated.expires = existing
        } else {
            updated.expires = candidate
        }
        return updated
    }

    /// Returns `true` only when `note` is `.low`, has a valid `yyyy-MM-dd` `expires` date,
    /// `today` is a valid `yyyy-MM-dd` date, and `expires <= today`.
    public static func isExpired(_ note: MemoryNote, today: String) -> Bool {
        guard note.importance == .low,
              let expires = note.expires.flatMap(canonicalDateString),
              let canonicalToday = canonicalDateString(today) else {
            return false
        }
        return expires <= canonicalToday
    }

    /// Validates and normalizes a strict `yyyy-MM-dd` Gregorian calendar date string.
    public static func canonicalDateString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(trimmed.utf8)
        guard bytes.count == 10,
              bytes[4] == UInt8(ascii: "-"),
              bytes[7] == UInt8(ascii: "-") else {
            return nil
        }
        for idx in [0, 1, 2, 3, 5, 6, 8, 9] {
            guard bytes[idx] >= UInt8(ascii: "0"), bytes[idx] <= UInt8(ascii: "9") else {
                return nil
            }
        }

        var calendar = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.timeZone = utc

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false

        guard let parsed = formatter.date(from: trimmed),
              formatter.string(from: parsed) == trimmed else {
            return nil
        }
        return trimmed
    }
}
