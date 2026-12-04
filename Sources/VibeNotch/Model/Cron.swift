import Foundation

/// A five-field cron expression (minute, hour, day of month, month, day of week), as Claude's
/// scheduled tasks use: `*`, numbers, lists, ranges and steps; Sunday is 0 or 7. As in standard cron,
/// when both the day of month and the day of week are restricted, either one matching is enough.
/// Local time.
struct Cron: Equatable {
    var minutes: Set<Int>
    var hours: Set<Int>
    var days: Set<Int>
    var months: Set<Int>
    /// 0 = Sunday … 6 = Saturday.
    var weekdays: Set<Int>
    /// Fields that do not start with "*" (standard cron's rule for the day fields).
    var daysRestricted: Bool
    var weekdaysRestricted: Bool

    init?(_ text: String) {
        let f = text.split(whereSeparator: \.isWhitespace)
        guard f.count == 5,
              let mi = Self.field(f[0], 0...59), let h = Self.field(f[1], 0...23), let d = Self.field(f[2], 1...31),
              let mo = Self.field(f[3], 1...12), var w = Self.field(f[4], 0...7) else { return nil }
        if w.remove(7) != nil { w.insert(0) }
        minutes = mi; hours = h; days = d; months = mo; weekdays = w
        daysRestricted = !f[2].hasPrefix("*")
        weekdaysRestricted = !f[4].hasPrefix("*")
    }

    /// One field: "*", "5", "1,15", "9-17", "*/15", "0-30/10", "5/20" (from 5 on, every 20).
    private static func field(_ s: Substring, _ range: ClosedRange<Int>) -> Set<Int>? {
        var out = Set<Int>()
        for part in s.split(separator: ",", omittingEmptySubsequences: false) {
            let pieces = part.split(separator: "/", omittingEmptySubsequences: false)
            guard pieces.count <= 2, let step = pieces.count == 2 ? Int(pieces[1]) : 1, step > 0 else { return nil }
            let base = pieces[0]
            let lo: Int, hi: Int
            if base == "*" {
                (lo, hi) = (range.lowerBound, range.upperBound)
            } else if let dash = base.firstIndex(of: "-") {
                guard let a = Int(base[..<dash]), let b = Int(base[base.index(after: dash)...]) else { return nil }
                (lo, hi) = (a, b)
            } else {
                guard let v = Int(base) else { return nil }
                (lo, hi) = (v, pieces.count == 2 ? range.upperBound : v)
            }
            guard range.contains(lo), range.contains(hi), lo <= hi else { return nil }
            out.formUnion(stride(from: lo, through: hi, by: step))
        }
        return out.isEmpty ? nil : out
    }

    private func dayMatches(_ day: Date, _ cal: Calendar) -> Bool {
        let c = cal.dateComponents([.day, .month, .weekday], from: day)
        guard let d = c.day, let m = c.month, let w = c.weekday, months.contains(m) else { return false }
        let byDay = days.contains(d), byWeekday = weekdays.contains(w - 1)
        switch (daysRestricted, weekdaysRestricted) {
        case (true, true): return byDay || byWeekday
        case (true, false): return byDay
        case (false, true): return byWeekday
        case (false, false): return true
        }
    }

    /// The first time after `now` it fires, looking up to four years ahead (enough for 29 February).
    func next(after now: Date, calendar cal: Calendar = .current) -> Date? {
        var day = cal.startOfDay(for: now)
        let hs = hours.sorted(), ms = minutes.sorted()
        for _ in 0..<(4 * 366 + 1) {
            if dayMatches(day, cal) {
                for h in hs {
                    for m in ms {
                        if let t = cal.date(bySettingHour: h, minute: m, second: 0, of: day), t > now { return t }
                    }
                }
            }
            guard let tomorrow = cal.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = tomorrow
        }
        return nil
    }

    /// The common forms in words: "Daily at 12:00", "Weekdays at 9:00", "Mondays at 9:00", "Hourly at
    /// :15", "Every 15 minutes", "Monthly on the 1st at 9:00". nil for anything else (then only the next
    /// run is shown).
    var text: String? {
        let everyMonth = months.count == 12
        let anyDay = !daysRestricted && !weekdaysRestricted
        guard everyMonth else { return nil }
        if minutes.count == 1, hours.count == 1, let m = minutes.first, let h = hours.first {
            let at = Fmt.clock(h, m)
            if anyDay { return String(format: L.t("cron.daily"), at) }
            if !daysRestricted, weekdays == [1, 2, 3, 4, 5] { return String(format: L.t("cron.weekdays"), at) }
            if !daysRestricted, weekdays.count == 1, let w = weekdays.first { return Fmt.weekly(w) + " " + String(format: L.t("cron.at"), at) }
            if !weekdaysRestricted, days.count == 1, let d = days.first { return String(format: L.t("cron.monthly"), d, at) }
            return nil
        }
        guard anyDay, hours.count == 24 else { return nil }
        if minutes.count == 1, let m = minutes.first { return String(format: L.t("cron.hourly"), m) }
        // Every n minutes from the top of the hour.
        let sorted = minutes.sorted()
        if sorted.count > 1, sorted.first == 0, let n = sorted.dropFirst().first, 60 % n == 0,
           sorted == Array(stride(from: 0, to: 60, by: n)) {
            return L.everyMinutes(n)
        }
        return nil
    }
}
