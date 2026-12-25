import Foundation
import Observation
import VibeNotchKit

enum SessionStatus {
    case idle, working, error, waiting
    /// The turn is over, but background work the agent started still runs; it continues when that ends.
    case background
}

@Observable
final class AgentSession: Identifiable {
    let key: String
    let agent: String
    let sessionId: String
    /// The desktop app's own id for this chat (Claude: `local_…`), used for deep links and pins.
    var hostId: String?
    var cwd: String?
    var title: String?
    var status: SessionStatus = .idle
    var tool: String?
    /// The call behind `tool` (its name and what it is about): a wait reported without details (the registry
    /// after a restart) shows the request the same way as the hook's.
    var call: Permission?
    /// What a waiting chat asks permission for: the request itself, or else (a wait reported without details)
    /// the tool call that has not ended.
    var request: Permission? {
        guard status == .waiting, question == nil else { return nil }
        if let permission { return permission }
        guard let call, call.tool != nil, call.tool == tool else { return nil }
        return call
    }
    var turnStartedAt: Date?
    var lastTurnDuration: TimeInterval?
    var statusSince: Date
    var lastEventAt: Date
    /// Last real activity (prompt, tool, permission, end of turn) from transcripts or hooks.
    /// Registry bookkeeping (e.g. the app re-spawning a chat's process) never moves it.
    var lastActivityAt: Date = .distantPast
    var pid: Int32?
    /// Backed by a live registry entry or process.
    var live = false
    /// Its end was told while its process still ran (the hook comes first): with the process, the chat goes.
    @ObservationIgnored var over = false
    /// Claude Code in a terminal (its registry entry names no desktop chat): shown whether or not the
    /// desktop app is open.
    var inTerminal = false
    var message: String?
    /// Parent chat: a session id (protocol / Codex) or, for Claude, the parent's desktop id (`local_…`).
    var parentId: String?
    var parentHostId: String?
    /// The pending permission request: what is asked, and (when the agent's hook is waiting) how to answer it.
    var permission: Permission?
    /// Earlier requests still held (tools called at once ask at once), oldest first: each is shown once the
    /// one in front of it is answered.
    @ObservationIgnored var heldPermissions: [Permission] = []
    /// An open call that asks the user in the app's own dialog (access to an app): the chat waits until it ends.
    @ObservationIgnored var dialog: Permission?
    /// From the agent's app (read-only): chat title, read state, archive, star.
    var appTitle: String?
    var appUnread: Bool?
    var archived = false
    var appStarred = false
    /// A run of this scheduled task (Claude desktop): marked with a clock; only the latest run is listed.
    var scheduledTask: String?
    /// Its last turn stopped on something only the user can do: what that is, in Claude's own summary of the
    /// turn (Claude desktop). A scheduled run is amber for it; any other chat is done, and asks.
    var needsYou: String?
    /// The user's first message — the title when nothing better is known.
    var firstPrompt: String?
    /// First line of the agent's last answer (shown for finished chats).
    var lastReply: String?
    /// First line of how the agent summed up this turn (Claude desktop): shown only when the turn has no
    /// answer in words (a recap is often in another language, and says something else).
    var recap: String?
    /// A question asked mid-turn (AskUserQuestion): the chat waits until it is answered in the agent's app.
    var question: Question?
    /// The question its last turn ended with. Only the user answers it: a turn the agent began by itself (a
    /// Monitor's event, a finished command, a timer) leaves it open, unless it ends with another one.
    var ask: String?
    /// What the chat, its turn over, wants from the user, in one line. Nil: nothing.
    var asksFor: String? { scheduledTask != nil ? needsYou ?? ask : ask ?? needsYou }
    /// The question last announced with an event ("" for `needsYou`), until the user writes.
    @ObservationIgnored var announcedAsk: String?
    /// When the user last wrote in it, and when the turn that answered that ended.
    @ObservationIgnored var promptedAt: Date = .distantPast
    @ObservationIgnored var answeredAt: Date = .distantPast
    /// Its last turn answered the user, or an earlier one did and that answer is still unread.
    var answered = false
    var turnEndedAt: Date?
    /// The end of turn last announced with an event ("done" / "asks you"): the same end reported by
    /// another source (transcript, hook, registry) is not announced twice.
    var announcedEndAt: Date = .distantPast
    /// The agent's plan (task list) and when it last changed; shown only while it belongs to the running turn.
    var plan: AgentPlan?
    var planAt: Date = .distantPast
    /// Background work this chat started and that still runs (from hooks), oldest first.
    var tasks: [RunningTask] = []
    /// Ids of tasks already over: a late list from the agent never brings them back.
    @ObservationIgnored var finishedTasks: Set<String> = []
    /// When a timer the agent set (CronCreate, ScheduleWakeup, /loop) will wake the chat — the earliest —
    /// and, for a repeating one, how often in words ("every 20 minutes"). Once its answer is read, it is in the background until then.
    var wakeAt: Date?
    var wakeEvery: String?
    /// What the chat waits for: its running tasks, servers excluded.
    var waitedTasks: [RunningTask] { tasks.filter { !$0.isServer } }
    /// Something in the chat runs right now: its own turn, or background work it waits for (a timer
    /// that will wake it is not running). Its row spins.
    var isRunningWork: Bool { status == .working || ((status == .background || status == .idle) && !waitedTasks.isEmpty) }
    /// Since when that runs: its turn, or, once it is over, the oldest work left.
    var runningSince: Date? { status == .idle ? waitedTasks.map(\.startedAt).min() : isRunningWork ? turnStartedAt : nil }
    /// Its turn is over, but not the chat: a timer will wake it, or its work still runs.
    var goesOn: Bool { wakeAt != nil || !waitedTasks.isEmpty }
    /// Fallback read rule (no app data): read once the user opened it from the notch or wrote in it.
    var seenAt: Date = .distantPast
    /// Last moment this chat was the open one in its app while the app was in front. An answer that
    /// arrives while the user is looking at the chat is read, whatever the app's own record says.
    var watchedAt: Date = .distantPast
    /// Claude: when its last turn ended while another chat was open in the app.
    var endedOffScreenAt: Date = .distantPast

    /// What the chat is about: the app's title, else the session name, else the first message.
    var displayTitle: String {
        if let t = appTitle { return t }
        if let t = title, !t.isEmpty { return t }
        if let p = firstPrompt, let l = ReplyText.firstLine(p) { return l }
        return project
    }

    var id: String { key }
    var project: String { cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? AgentInfo.shortName(agent) }

    init(agent: String, sessionId: String, now: Date) {
        self.key = "\(agent):\(sessionId)"
        self.agent = agent
        self.sessionId = sessionId
        self.statusSince = now
        self.lastEventAt = now
    }
}

/// A background command or subagent of a chat. A command's process is found among the agent's
/// children (its output goes to `…/tasks/<id>.output`) and watched until it exits.
struct RunningTask: Identifiable, Equatable {
    var id: String
    var description: String
    var type: String
    var startedAt: Date
    var pid: Int32?
    /// Ports its processes listen on: then it is a server, which nobody waits for.
    var ports: [Int] = []
    var isServer: Bool { !ports.isEmpty }
    /// A shell command or a Monitor (a command watched for events); anything else (a subagent, a workflow)
    /// is an agent at work.
    var isCommand: Bool { type == "shell" || type == "monitor" }
}

struct Question: Equatable {
    var text: String
}

struct Permission: Equatable {
    var tool: String?
    /// The tool's own name (Bash, mcp__server__tool…): what is asked, said the same way for every tool.
    var name: String?
    var detail: String?
    /// Set while the agent's hook waits for an answer from the notch.
    var replyId: String?
}

/// A short event shown under the notch.
struct Island: Identifiable, Equatable {
    enum Kind { case permission, question, done, error, info }
    let id = UUID()
    var kind: Kind
    var title: String
    /// The chat it is about.
    var subtitle: String?
    /// What it says, under the title: the first line of the answer, what broke.
    var text: String? = nil
    /// Every event lives seven seconds (slower while pointed at); a permission request that can be answered
    /// here, about a minute (its row keeps the buttons as long as its hook waits).
    var duration: TimeInterval = 7
    /// For permission and question events: the chat, so the island can show the request and its buttons.
    var sessionKey: String?
    /// VibeNotch's own notice (connected, could not connect): the mascot before the title.
    var mascot: Mascot.Eyes? = nil
    /// No words, only the mascot's eyes under the notch: hello on launch (they open), goodbye on quit (they close).
    var isFace: Bool { title.isEmpty && mascot != nil }
}
