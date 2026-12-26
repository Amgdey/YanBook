import Foundation

/// Persisted reading statistics (zero-timer timestamp-based tracking for minimal battery impact).
struct ReadingStats: Codable, Hashable {
    /// Total reading seconds per calendar day (`"yyyy-MM-dd"` -> seconds)
    var dailySeconds: [String: Int]
    /// Total reading seconds per bookId
    var bookSeconds: [String: Int]
    /// Total chapters opened/read
    var totalChaptersRead: Int

    init(
        dailySeconds: [String: Int] = [:],
        bookSeconds: [String: Int] = [:],
        totalChaptersRead: Int = 0
    ) {
        self.dailySeconds = dailySeconds
        self.bookSeconds = bookSeconds
        self.totalChaptersRead = totalChaptersRead
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dailySeconds = (try? c.decodeIfPresent([String: Int].self, forKey: .dailySeconds)) ?? [:]
        bookSeconds = (try? c.decodeIfPresent([String: Int].self, forKey: .bookSeconds)) ?? [:]
        totalChaptersRead = (try? c.decodeIfPresent(Int.self, forKey: .totalChaptersRead)) ?? 0
    }

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func dayKey(for date: Date = Date()) -> String {
        dayFormatter.string(from: date)
    }

    var totalSeconds: Int {
        dailySeconds.values.reduce(0, +)
    }

    var todaySeconds: Int {
        dailySeconds[Self.dayKey()] ?? 0
    }

    var activeReadingDays: Int {
        dailySeconds.values.filter { $0 > 0 }.count
    }

    /// Consecutive reading days ending today (or yesterday if not yet read today).
    var currentStreakDays: Int {
        let cal = Calendar.current
        var date = cal.startOfDay(for: Date())
        if (dailySeconds[Self.dayKey(for: date)] ?? 0) <= 0 {
            guard let yesterday = cal.date(byAdding: .day, value: -1, to: date),
                  (dailySeconds[Self.dayKey(for: yesterday)] ?? 0) > 0 else {
                return 0
            }
            date = yesterday
        }
        var streak = 0
        while (dailySeconds[Self.dayKey(for: date)] ?? 0) > 0 {
            streak += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: date) else { break }
            date = prev
        }
        return streak
    }

    struct DailyPoint: Identifiable {
        let id: String
        let label: String
        let seconds: Int
    }

    /// Returns the last 7 days (oldest -> today) for chart display.
    func last7DaysPoints() -> [DailyPoint] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let shortFormatter = DateFormatter()
        shortFormatter.dateFormat = "M/d"

        return (0..<7).reversed().compactMap { offset -> DailyPoint? in
            guard let d = cal.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let key = Self.dayKey(for: d)
            let label = offset == 0 ? "今天" : shortFormatter.string(from: d)
            return DailyPoint(id: key, label: label, seconds: dailySeconds[key] ?? 0)
        }
    }

    static func formatDuration(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s < 60 {
            return "\(s) 秒"
        }
        let mins = s / 60
        if mins < 60 {
            return "\(mins) 分钟"
        }
        let hours = mins / 60
        let remMins = mins % 60
        return remMins > 0 ? "\(hours) 小时 \(remMins) 分" : "\(hours) 小时"
    }
}
