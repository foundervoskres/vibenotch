import Foundation

/// Minimal built-in localisation (English + Russian) without resource bundles. Follows the system language.
enum L {
    static let isRussian: Bool = {
        let langs = Locale.preferredLanguages
        return langs.contains { $0.hasPrefix("ru") } && !(langs.first ?? "").hasPrefix("en")
    }()

    static func t(_ key: String) -> String {
        (isRussian ? ru[key] : en[key]) ?? en[key] ?? key
    }

    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return one }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return few }
        return many
    }


    /// What a chat waits for in the background, by kind: "In background · 2 subagents, 1 command"; only the
    /// kinds present.
    static func background(agents: Int, commands: Int, russian: Bool = isRussian) -> String {
        var kinds: [String] = []
        if agents > 0 {
            kinds.append("\(agents) " + (russian ? plural(agents, "субагент", "субагента", "субагентов") : agents == 1 ? "subagent" : "subagents"))
        }
        if commands > 0 {
            kinds.append("\(commands) " + (russian ? plural(commands, "команда", "команды", "команд") : commands == 1 ? "command" : "commands"))
        }
        return ([russian ? "В фоне" : "In background"] + (kinds.isEmpty ? [] : [kinds.joined(separator: ", ")])).joined(separator: " · ")
    }

    /// The user's apps and processes not listed by name.
    static var otherApps: String { isRussian ? "Другие приложения" : "Other apps" }

    /// "3 ports"
    static func ports(_ n: Int) -> String {
        isRussian ? "\(n) " + plural(n, "порт", "порта", "портов") : "\(n) " + (n == 1 ? "port" : "ports")
    }

    /// "Every 15 minutes"
    static func everyMinutes(_ n: Int) -> String {
        isRussian ? plural(n, "Каждую \(n) минуту", "Каждые \(n) минуты", "Каждые \(n) минут") : "Every \(n) minutes"
    }

    /// What a permission request asks to do, said the same way for every tool: "Run command", "Edit file";
    /// any other tool by its own name in words ("mcp__scheduled-tasks__update_scheduled_task" → "Update scheduled task").
    static func action(_ tool: String, russian: Bool = isRussian) -> String {
        switch tool {
        case "Bash", "BashOutput", "PowerShell", "shell", "exec_command", "local_shell", "unified_exec":
            return russian ? "Выполнить команду" : "Run command"
        case "Edit", "MultiEdit", "NotebookEdit", "apply_patch": return russian ? "Изменить файл" : "Edit file"
        case "Write": return russian ? "Создать файл" : "Write file"
        case "Read", "NotebookRead": return russian ? "Прочитать файл" : "Read file"
        case "Grep", "Glob": return russian ? "Искать в файлах" : "Search files"
        case "WebFetch": return russian ? "Открыть страницу" : "Open page"
        case "WebSearch": return russian ? "Искать в интернете" : "Search the web"
        case "ExitPlanMode": return russian ? "Принять план" : "Approve plan"
        case "Task", "Agent": return russian ? "Запустить агента" : "Start agent"
        default:
            // An MCP tool by its own part of the name; words from snake_case, kebab-case and camelCase.
            let name = tool.components(separatedBy: "__").last ?? tool
            var words = ""
            for c in name {
                if c == "_" || c == "-" { words += " " } else if c.isUppercase, let l = words.last, l != " " { words += " " + c.lowercased() } else { words += c.lowercased() }
            }
            let t = words.split(separator: " ").joined(separator: " ")
            return t.prefix(1).uppercased() + t.dropFirst()
        }
    }

    /// "1 running", "2 выполняются"
    static func running(_ n: Int) -> String {
        isRussian ? "\(n) " + plural(n, "выполняется", "выполняются", "выполняются") : "\(n) running"
    }

    static let en: [String: String] = [
        "no.sessions": "No chats right now",
        "no.sessions.hint": "Chats from Claude, Codex and DeepSeek appear here by themselves.",
        "open": "Open",
        "allow": "Allow",
        "deny": "Deny",
        "hide": "Hide from notch",
        "earlier": "Earlier",
        "putBack": "Put back in the list",
        "remove": "Remove from here; the chat itself stays",
        "keep": "Keep in the list until you reply",
        "unkeep": "Stop keeping in the list",
        "expand": "Expand",
        "collapse": "Collapse",
        "pinned.app": "Pinned in the app",
        "pin.panel": "Keep panel open",
        "unpin.panel": "Close when the pointer leaves",
        "settings": "Settings…",
        "quit": "Quit VibeNotch",
        "stop": "Stop",
        "stop.confirm.title": "Stop process?",
        "stop.confirm.body": "%@ (pid %d) on port %d will be stopped.",
        "task.stop.title": "Stop the command?",
        "task.stop.body": "%@ (pid %d) and what it started will be stopped. The agent sees it end.",
        "cancel": "Cancel",
        "cpu": "CPU",
        "memory": "Memory",
        "memory.low": "Memory low",
        "schedule.title": "Scheduled",
        "schedule.next": "next",
        "schedule.nextOne": "next",
        "schedule.runningNow": "Running now",
        "wake.today": "Wakes at %@",
        "wake.day": "Wakes %@ at %@",
        "schedule.oneOff": "One-off",
        "cron.daily": "Daily at %@",
        "cron.weekdays": "Weekdays at %@",
        "cron.at": "at %@",
        "cron.monthly": "Monthly on day %d at %@",
        "cron.hourly": "Hourly at :%02d",
        "today": "today",
        "tomorrow": "tomorrow",
        "schedule.run": "A scheduled run",
        "schedule.failed": "A scheduled task's last run failed",
        "schedule.needsYou": "A scheduled run needs you",
        "schedule.openTask": "Open in Claude's Scheduled",
        "schedule.openRun": "Open this run",
        "mac.hot": "running hot",
        "update.available": "VibeNotch %@ is out",
        "update.button": "Update",
        "update.updating": "Updating…",
        "mac.hottest": "most: %@",
        "mac.loading": "What's loading your Mac",
        "mac.nothing": "Nothing is loading your Mac",
        "mac.ports": "Open ports",
        "mac.details": "Show what uses the Mac",
        "port.stop": "Stop",
        "island.permission": "Needs permission",
        "island.done": "Done",
        "island.answered": "Answered",
        "island.question": "Asks you",
        "island.error": "Failed",
        "working": "working",
        "idle": "done",
        "task.shell": "Background command",
        "task.subagent": "Background subagent",
        "error": "Failed",
        "hooks.connected": "%@ connected",
        "hooks.failed": "Couldn’t connect %@",
        "hooks.why": "permission requests will show up here",
        // Settings
        "s.general": "General",
        "s.shortcuts": "Shortcuts",
        "s.chats": "Chats",
        "s.readLimit": "Hide read chats after",
        "s.readLimit.note": "Chats that work or wait for you always stay; unread ones until you read them, up to a day.",
        "s.shortcut.open": "Open the panel",
        "s.shortcut.press": "Press keys…",
        "s.shortcut.reset": "Back to %@",
        "s.shortcut.keys": "↑↓ choose · Return open · Esc close",
        "s.where": "Show in",
        "s.where.auto": "Notch, if the Mac has one",
        "s.where.menubar": "Menu bar",
        "s.look": "Look",
        "s.look.classic": "Classic",
        "s.look.glass": "Liquid Glass",
        "s.login": "Launch at login",
        "s.sounds": "Notification sounds",
        "s.hide": "Hide from screenshots and screen recording",
        "s.about": "VibeNotch is open source (MIT). Everything stays on this Mac.",
        "s.error": "Could not change this: ",
    ]

    static let ru: [String: String] = [
        "no.sessions": "Сейчас нет чатов",
        "no.sessions.hint": "Чаты Claude, Codex и DeepSeek появятся здесь сами.",
        "open": "Открыть",
        "allow": "Разрешить",
        "deny": "Отклонить",
        "hide": "Скрыть из чёлки",
        "earlier": "Ранее",
        "putBack": "Вернуть в список",
        "remove": "Убрать отсюда, сам чат останется",
        "keep": "Оставить в списке, пока не ответишь",
        "unkeep": "Больше не держать в списке",
        "expand": "Развернуть",
        "collapse": "Свернуть",
        "pinned.app": "Закреплено в приложении",
        "pin.panel": "Не сворачивать панель",
        "unpin.panel": "Снова сворачивать",
        "settings": "Настройки…",
        "quit": "Выйти из VibeNotch",
        "stop": "Остановить",
        "stop.confirm.title": "Остановить процесс?",
        "stop.confirm.body": "%@ (pid %d) на порту %d будет остановлен.",
        "task.stop.title": "Остановить команду?",
        "task.stop.body": "%@ (pid %d) и всё, что она запустила, будет остановлено. Агент увидит, что команда закончилась.",
        "cancel": "Отмена",
        "cpu": "CPU",
        "memory": "Память",
        "memory.low": "Памяти мало",
        "schedule.title": "По расписанию",
        "schedule.next": "следующий",
        "schedule.nextOne": "следующая",
        "schedule.runningNow": "Выполняется сейчас",
        "wake.today": "Проснётся в %@",
        "wake.day": "Проснётся %@ в %@",
        "schedule.oneOff": "Разово",
        "cron.daily": "Ежедневно в %@",
        "cron.weekdays": "По будням в %@",
        "cron.at": "в %@",
        "cron.monthly": "Ежемесячно, %d-го в %@",
        "cron.hourly": "Каждый час в :%02d",
        "today": "сегодня",
        "tomorrow": "завтра",
        "schedule.run": "Запуск по расписанию",
        "schedule.failed": "Последний запуск задачи завершился ошибкой",
        "schedule.needsYou": "Запуск по расписанию ждёт тебя",
        "schedule.openTask": "Открыть в разделе Scheduled в Claude",
        "schedule.openRun": "Открыть этот запуск",
        "mac.hot": "греется",
        "update.available": "Вышла VibeNotch %@",
        "update.button": "Обновить",
        "update.updating": "Обновляю…",
        "mac.hottest": "больше всех: %@",
        "mac.loading": "Что нагружает Mac",
        "mac.nothing": "Ничего не нагружает Mac",
        "mac.ports": "Открытые порты",
        "mac.details": "Что нагружает Mac",
        "port.stop": "Стоп",
        "island.permission": "Нужно разрешение",
        "island.done": "Готово",
        "island.answered": "Ответил",
        "island.question": "Ждёт ответа",
        "island.error": "Ошибка",
        "working": "работает",
        "idle": "готово",
        "task.shell": "Фоновая команда",
        "task.subagent": "Фоновый субагент",
        "error": "Ошибка",
        "hooks.connected": "%@ подключён",
        "hooks.failed": "Не удалось подключить %@",
        "hooks.why": "запросы разрешений будут видны здесь",
        "s.general": "Общие",
        "s.shortcuts": "Клавиши",
        "s.chats": "Чаты",
        "s.readLimit": "Прочитанные чаты скрываются через",
        "s.readLimit.note": "Чаты, которые работают или ждут тебя, видны всегда; непрочитанные — пока не прочтёшь, до суток.",
        "s.shortcut.open": "Открыть панель",
        "s.shortcut.press": "Нажмите сочетание…",
        "s.shortcut.reset": "Вернуть %@",
        "s.shortcut.keys": "↑↓ выбрать · Return открыть · Esc закрыть",
        "s.where": "Где показывать",
        "s.where.auto": "В чёлке, если она есть",
        "s.where.menubar": "Строка меню",
        "s.look": "Вид",
        "s.look.classic": "Классика",
        "s.look.glass": "Liquid Glass",
        "s.login": "Запускать при входе",
        "s.sounds": "Звук уведомлений",
        "s.hide": "Скрывать со скриншотов и записи экрана",
        "s.about": "VibeNotch — открытый проект (MIT). Все данные остаются на этом Mac.",
        "s.error": "Не удалось изменить: ",
    ]
}

enum Fmt {
    /// "now", "2m", "1h", "yesterday", then a date — localized. `ago` adds "ago" where it reads naturally.
    static func age(since d: Date, now: Date, ago: Bool) -> String {
        let s = max(0, now.timeIntervalSince(d))
        let ru = L.isRussian
        if s < 60 { return ru ? "сейчас" : "now" }
        if s < 3600 {
            let m = Int(s / 60)
            return ru ? "\(m) мин" + (ago ? " назад" : "") : "\(m)m" + (ago ? " ago" : "")
        }
        let cal = Calendar.current
        if s < 24 * 3600, cal.isDate(d, inSameDayAs: now) || s < 6 * 3600 {
            let h = Int(s / 3600)
            return ru ? "\(h) ч" + (ago ? " назад" : "") : "\(h)h" + (ago ? " ago" : "")
        }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(d, inSameDayAs: y) { return ru ? "вчера" : "yesterday" }
        let f = DateFormatter()
        f.locale = Locale(identifier: ru ? "ru_RU" : "en_US")
        f.setLocalizedDateFormatFromTemplate("dMMM")
        return f.string(from: d)
    }

    /// How long something has run, next to its spinner: "<1m" in its first minute, then "3m", "1h".
    static func elapsed(since d: Date, now: Date) -> String {
        now.timeIntervalSince(d) < 60 ? (L.isRussian ? "<1 мин" : "<1m") : age(since: d, now: now, ago: false)
    }

    /// A choice of time in words: "15 minutes", "1 hour", "3 часа".
    static func span(_ t: TimeInterval) -> String {
        let ru = L.isRussian
        if t < 3600 {
            let m = Int(t / 60)
            return ru ? "\(m) " + L.plural(m, "минута", "минуты", "минут") : "\(m) minutes"
        }
        let h = Int(t / 3600)
        return ru ? "\(h) " + L.plural(h, "час", "часа", "часов") : (h == 1 ? "1 hour" : "\(h) hours")
    }

    /// How long a server has run, short: "<1m", "19m", "3h", "4d".
    static func uptime(since d: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(d)), ru = L.isRussian
        if s < 60 { return ru ? "<1 мин" : "<1m" }
        if s < 3600 { return ru ? "\(Int(s / 60)) мин" : "\(Int(s / 60))m" }
        if s < 86400 { return ru ? "\(Int(s / 3600)) ч" : "\(Int(s / 3600))h" }
        return ru ? "\(Int(s / 86400)) д" : "\(Int(s / 86400))d"
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        if s < 60 { return L.isRussian ? "\(s) с" : "\(s)s" }
        if s < 3600 { return L.isRussian ? "\(s / 60) мин" : "\(s / 60)m" }
        let h = s / 3600, m = (s % 3600) / 60
        if m == 0 { return L.isRussian ? "\(h) ч" : "\(h)h" }
        return L.isRussian ? "\(h) ч \(m) мин" : "\(h)h \(m)m"
    }

    /// "12:11" (or "12:11 PM") in the system language.
    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: L.isRussian ? "ru_RU" : "en_US")
        f.setLocalizedDateFormatFromTemplate("jmm")
        return f.string(from: d)
    }

    /// "12:00" for an hour and minute of the day.
    static func clock(_ h: Int, _ m: Int) -> String {
        time(Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date())
    }

    /// "today", "tomorrow", the short weekday within a week ("пн", "Mon"), else the date ("25 нояб.").
    static func day(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDate(d, inSameDayAs: now) { return L.t("today") }
        if let t = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: t) { return L.t("tomorrow") }
        let f = DateFormatter()
        f.locale = Locale(identifier: L.isRussian ? "ru_RU" : "en_US")
        f.setLocalizedDateFormatFromTemplate(d.timeIntervalSince(now) < 6 * 86400 ? "EEE" : "dMMM")
        return f.string(from: d)
    }

    /// "По понедельникам" / "Mondays" (0 = Sunday).
    static func weekly(_ w: Int) -> String {
        let ru = ["По воскресеньям", "По понедельникам", "По вторникам", "По средам", "По четвергам", "По пятницам", "По субботам"]
        let en = ["Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays"]
        return (L.isRussian ? ru : en)[max(0, min(6, w))]
    }

    /// The next run: "tomorrow ~12:00", "Mon ~9:00". "~": Claude starts runs a few minutes after the
    /// scheduled time, by an amount it does not tell.
    static func nextRun(_ d: Date, now: Date = Date()) -> String { day(d, now: now) + " ~" + time(d) }

    /// When a timer will wake a chat: "Wakes at 15:40", "Wakes tomorrow at 9:00"; a repeating one adds
    /// how often ("· every 20 minutes").
    static func wake(_ d: Date, every: String?, now: Date = Date()) -> String {
        let when = Calendar.current.isDate(d, inSameDayAs: now)
            ? String(format: L.t("wake.today"), time(d)) : String(format: L.t("wake.day"), day(d, now: now), time(d))
        return [when, every].compactMap { $0 }.joined(separator: " · ")
    }

    /// A one-off task: "One-off · Nov 25, 9:30" / "Разово · 25 нояб., 9:30".
    static func oneOff(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: L.isRussian ? "ru_RU" : "en_US")
        f.setLocalizedDateFormatFromTemplate("dMMMjmm")
        return L.t("schedule.oneOff") + " · " + f.string(from: d)
    }

    /// Memory in the system language: "640 MB", "1.2 GB" / "1,2 ГБ".
    static func bytes(_ b: Double) -> String {
        let ru = L.isRussian
        let gb = b / 1_073_741_824
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: ru ? "ru_RU" : "en_US")
        if gb < 1 {
            f.maximumFractionDigits = 0
            return (f.string(from: NSNumber(value: b / 1_048_576)) ?? "0") + (ru ? " МБ" : " MB")
        }
        f.maximumFractionDigits = 1
        return (f.string(from: NSNumber(value: gb)) ?? "0") + (ru ? " ГБ" : " GB")
    }
}
