import Foundation

/// A Claude desktop scheduled task, from the app's own list
/// (`claude-code-sessions/<account>/<org>/scheduled-tasks.json`, read-only). Only what is shown is
/// kept: name, schedule, on or off, last run. Its runs are ordinary Claude desktop chats with
/// `scheduledTaskId`.
struct ScheduledTask: Equatable, Identifiable {
    var id: String
    var title: String
    /// Repeats on a cron schedule (`cron` is nil if VibeNotch cannot read the expression).
    var repeats = false
    var cron: Cron?
    /// A one-off task: when it fires.
    var fireAt: Date?
    var enabled = true
    var lastRunAt: Date?

    /// The next time it fires: from its cron, or a one-off still to come.
    func next(after now: Date) -> Date? {
        if repeats { return cron?.next(after: now) }
        return fireAt.flatMap { $0 > now ? $0 : nil }
    }

    /// Worth showing: on and still to run (repeating, or a one-off not fired yet) — or running right now.
    func isShown(now: Date, running: Bool) -> Bool {
        running || enabled && (repeats || (fireAt.map { $0 > now } ?? false))
    }

    /// All tasks in one `scheduled-tasks.json`; nil when it cannot be read (then nothing is shown).
    static func tasks(_ data: Data) -> [ScheduledTask]? {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = j["scheduledTasks"] as? [[String: Any]] else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return list.compactMap { t in
            guard let id = t["id"] as? String, !id.isEmpty else { return nil }
            let name = (t["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let cronText = (t["cronExpression"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let last = (t["lastRunAt"] as? String).flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
            return ScheduledTask(id: id, title: name.isEmpty ? humanized(id) : name,
                                 repeats: cronText != nil, cron: cronText.flatMap(Cron.init),
                                 fireAt: (t["fireAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) },
                                 enabled: t["enabled"] as? Bool ?? false, lastRunAt: last)
        }
    }

    /// "weekly-changelog_draft" → "Weekly changelog draft".
    static func humanized(_ id: String) -> String {
        let words = id.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            .split(separator: " ").joined(separator: " ")
        guard let first = words.first else { return id }
        return first.uppercased() + words.dropFirst()
    }
}
