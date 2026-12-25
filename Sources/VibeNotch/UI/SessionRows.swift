import AppKit
import VibeNotchKit
import SwiftUI

enum Metrics {
    static let rowHeight: CGFloat = 50
    static let childRowHeight: CGFloat = 42
    static let taskRowHeight: CGFloat = 28
    static let rowSpacing: CGFloat = 4
    /// The "Earlier" line under the chats.
    static let earlierLine: CGFloat = 28
    /// Extra room above a new group under a chat; its hairline sits in the middle of the gap.
    static let groupGap: CGFloat = 6
    static let maxRows = 6
    /// The list scrolls beyond the height of `maxRows` chat rows (task rows are lower, so more of them fit), with
    /// room for a couple of taller ones: a plan's bar, a command on two lines.
    static let maxHeight = CGFloat(maxRows) * rowHeight + CGFloat(maxRows - 1) * rowSpacing + 24
    /// With the sections below open the list gives up room, down to two rows (it scrolls the rest).
    static let minHeight = 2 * rowHeight + rowSpacing
    /// The open panel never grows taller than this (its window, and the screen under the notch).
    static let panelLimit: CGFloat = 740
}

struct SessionList: View {
    let model: AppModel
    let live: Bool
    /// What the panel has for the chats.
    var room = Metrics.maxHeight

    var body: some View {
        let rows = model.store.rows
        let earlier = model.store.earlier
        let open = model.ui.earlierOpen && !earlier.isEmpty
        // Opened, "Earlier" grows downwards into all the room there is: the chats above it stay where they are,
        // as long as both fit.
        let most = open ? room : Metrics.maxHeight + (earlier.isEmpty ? 0 : Metrics.rowSpacing + Metrics.earlierLine)
        ScrollViewReader { proxy in
            // The measuring twin lays out the same rows (never drawn), so permission details of any length fit.
            TimelineView(.periodic(from: .now, by: live ? 30 : 86400)) { ctx in
                ChatsAndEarlier(height: max(Metrics.minHeight, min(most, room))) {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: Metrics.rowSpacing) {
                            if rows.isEmpty { empty }
                            ForEach(rows) { r in RowView(row: r, model: model, live: live, now: ctx.date).transition(.opacity) }
                        }
                        .fadesWhereItScrolls()
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    if !earlier.isEmpty { EarlierLine(model: model, live: live) }
                    if open {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: Metrics.rowSpacing) {
                                ForEach(earlier) { r in
                                    RowView(row: r, model: model, live: live, now: ctx.date, earlier: true).id(r.id).transition(.opacity)
                                }
                            }
                            .fadesWhereItScrolls()
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .transition(.opacity)
                    }
                }
            }
            // Heights change with the state (one line for working, two otherwise): ease them with the panel's spring.
            .animation(live ? model.ui.spring : nil,
                       value: live ? rows.map { "\($0.id)|\(model.store.attention($0.session).rawValue)|\(model.store.livePlan($0.session) != nil)" } : [])
            // The chat chosen with ↑↓ stays in view.
            .onChange(of: model.ui.selected) { _, key in
                // Only a choice made with the keys scrolls: a row under the pointer must not slide away.
                if live, model.ui.pinned, let key, NSApp.currentEvent?.type == .keyDown {
                    withAnimation(model.ui.spring) { proxy.scrollTo(ScrollFade.Row(id: key)) }
                }
            }
        }
    }

    private static let emptyHeight: CGFloat = 54

    @ViewBuilder private var empty: some View {
        Group {
            if live {
                EmptyChats()
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(BottomTile())
            } else {
                Color.clear
            }
        }
        .frame(height: Self.emptyHeight)
    }
}

/// The chats; under them, when there are any, the "Earlier" line and, opened, its chats. Each list is as tall as
/// its content while everything fits the height. Beyond it the lists scroll, each on its own, and the line stays
/// in sight: "Earlier" gets the room it needs, the chats give it up down to two rows. One view either way: a list
/// that grows past the limit is not built anew, so nothing in it blinks or jumps.
struct ChatsAndEarlier: Layout {
    let height: CGFloat

    private func heights(_ subviews: Subviews, width: CGFloat?) -> [CGFloat] {
        Self.fit(subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }, in: height)
    }
    /// The heights of the chats, the line and its chats, from what each would take.
    static func fit(_ full: [CGFloat], in height: CGFloat) -> [CGFloat] {
        var h = full
        let line = h.count > 1 ? h[1] + Metrics.rowSpacing : 0
        let earlier = h.count > 2 ? h[2] + Metrics.rowSpacing : 0
        h[0] = min(h[0], max(Metrics.minHeight, height - line - earlier))
        if h.count > 2 { h[2] = max(0, min(h[2], height - line - h[0] - Metrics.rowSpacing)) }
        return h
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let h = heights(subviews, width: proposal.width)
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: h.reduce(0, +) + CGFloat(h.count - 1) * Metrics.rowSpacing)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (v, h) in zip(subviews, heights(subviews, width: bounds.width)) {
            v.place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: h))
            y += h + Metrics.rowSpacing
        }
    }
}

/// Under the last chat, only when there are any: opens the chats that left the list.
private struct EarlierLine: View {
    let model: AppModel
    let live: Bool
    private let hover = State(initialValue: false)

    var body: some View {
        let ui = model.ui
        Button {
            ui.selected = nil
            withAnimation(ui.spring) { ui.earlierOpen.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(L.t("earlier")).font(.system(size: 12, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(ui.earlierOpen ? 180 : 0))
                Spacer(minLength: 0)
            }
            .foregroundStyle(live && hover.wrappedValue ? Theme.text : Theme.secondary)
            .padding(.horizontal, 12)   // under the icons
            .frame(height: Metrics.earlierLine)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.wrappedValue = $0 }
    }
}

/// A chat, or one of its plan steps or background tasks. A new group under a chat starts after a hairline.
private struct RowView: View {
    let row: SessionStore.Row
    let model: AppModel
    let live: Bool
    let now: Date
    /// One of the chats that left the list (see `SessionRow.earlier`).
    var earlier = false
    var body: some View {
        content
            .padding(.top, row.divided ? Metrics.groupGap : 0)
            .overlay { TreeLines(row: row).allowsHitTesting(false) }
            .overlay(alignment: .top) {
                if row.divided {
                    // From the parent's line to the right edge, in the middle of the gap above the row.
                    Rectangle().fill(Theme.hairline).frame(height: 0.5)
                        .padding(.leading, SessionRow.iconCenter(row.depth - 1) + 10).padding(.trailing, 10)
                        .offset(y: (Metrics.groupGap - Metrics.rowSpacing) / 2)
                }
            }
            .clearOfTheFade(row.id)
    }

    @ViewBuilder private var content: some View {
        if let t = row.task {
            // A running task is a step in progress. A command is code. Each shows how long it has run (one
            // that hangs is worth noticing).
            let text = t.description.isEmpty ? L.t(t.isCommand ? "task.shell" : "task.subagent") : t.description
            // A command whose process is known can be stopped from here (a subagent only in its app).
            ChildRow(status: .active, text: text, elapsed: elapsed(since: t.startedAt),
                     session: row.session, depth: row.depth, live: live, still: model.ui.reduceMotion,
                     stop: live && t.isCommand ? t.pid.map { pid in { PortsModel.confirmStop(command: text, pid: pid) } } : nil)
        } else if let st = row.step?.step {
            ChildRow(status: st.status, text: st.status == .active ? st.activeText ?? st.text : st.text,
                     session: row.session, depth: row.depth, live: live, still: model.ui.reduceMotion)
        } else {
            SessionRow(session: row.session, depth: row.depth, row: row, model: model, live: live, now: now, earlier: earlier)
        }
    }

    /// Minutes are enough: the list refreshes every 30 s.
    private func elapsed(since start: Date) -> String? { Fmt.elapsed(since: start, now: now) }
}

/// A row under a chat — a step of its plan or a background task — as a checklist: done — a check, struck
/// through; in progress — a small spinner, in plain text; still to do — an empty circle.
private struct ChildRow: View {
    let status: AgentPlan.Status
    let text: String
    var elapsed: String? = nil
    let session: AgentSession
    let depth: Int
    var live = true
    var still = false
    /// Stops the background command (shown on hover instead of its time).
    var stop: (() -> Void)? = nil
    // Plain State storage: the @State macro needs Xcode's SwiftUI macro plugin, which Command Line Tools lack.
    private let hover = State(initialValue: false)

    var body: some View {
        HStack(spacing: 8) {
            // Room for the line from the parent (drawn by the list, see `TreeLines`).
            Color.clear.frame(width: 12).padding(.leading, SessionRow.iconCenter(depth - 1) - 1)
            Group {
                switch status {
                case .done: Image(systemName: "checkmark.circle").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                case .active:
                    if live { Spinner(still: still) } else { Circle().fill(Theme.working).frame(width: 6, height: 6) }
                case .pending: Image(systemName: "circle").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                }
            }
            .frame(width: 12, height: 12)
            Text(verbatim: text)
                .font(.system(size: 12))
                .strikethrough(status == .done, color: Theme.tertiary)
                .foregroundStyle(status == .active ? Theme.text : status == .done ? Theme.tertiary : Theme.secondary)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            ZStack(alignment: .trailing) {
                if let elapsed {
                    Text(elapsed).font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary)
                        .opacity(stop != nil && hover.wrappedValue ? 0 : 1)
                }
                if let stop, hover.wrappedValue { SmallButton(title: L.t("port.stop"), action: stop) }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Metrics.taskRowHeight)
        .contentShape(Rectangle())
        .onHover { hover.wrappedValue = $0 }
        .onTapGesture { DeepLink.open(session) }
    }
}

/// The step in progress and a thin bar of the whole plan: done — light, current — white and breathing,
/// still to do — faint.
private struct PlanLine: View {
    let plan: AgentPlan
    let live: Bool
    let reduceMotion: Bool

    var body: some View {
        let cur = plan.current ?? 0
        VStack(alignment: .leading, spacing: 5) {
            Text(plan.steps[cur].activeText ?? plan.steps[cur].text)
                .font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(1)
            HStack(spacing: 2) {
                ForEach(Array(plan.steps.enumerated()), id: \.offset) { i, st in
                    switch st.status {
                    case .done: Capsule().fill(Color.white.opacity(0.4))
                    case .active:
                        if live { DotView(status: .working, reduceMotion: reduceMotion, capsule: true) } else { Capsule().fill(Theme.working) }
                    case .pending: Capsule().fill(Color.white.opacity(0.14))
                    }
                }
            }
            .frame(maxWidth: CGFloat(min(plan.steps.count, 10)) * 22, alignment: .leading)
            .frame(height: 3)
        }
    }
}

struct SessionRow: View {
    let session: AgentSession
    var depth = 0
    var row: SessionStore.Row? = nil
    let model: AppModel
    /// false for the invisible measuring twin: same layout, no live parts (spinner, hover).
    var live = true
    /// From the list's single shared ticker (every 30 s).
    var now = Date()
    /// One of the chats that left the list: plain whatever its state, and no × (it is hidden already) but ↩ (put back)
    /// and a bin (off this list too).
    var earlier = false
    // Plain State storage: the @State macro needs Xcode's SwiftUI macro plugin, which Command Line Tools lack.
    private let hover = State(initialValue: false)

    /// The state the row shows.
    private var attention: SessionStore.Attention {
        let a = model.store.attention(session)
        return earlier && a != .working && a != .background ? .read : a
    }

    var body: some View {
        let s = session
        let store = model.store
        let attention = attention
        // Waiting for the user: the agent is stopped on a permission request or a question mid-turn.
        let waiting = attention == .waiting
        let hovering = live && hover.wrappedValue
        let closable = hovering && !earlier
        let kept = !earlier && store.kept[s.key] != nil
        // One highlight for the pointer and the keyboard: the selected chat.
        let selected = live && model.ui.selected == s.key
        let nested = depth > 0
        let permission = s.status == .waiting ? s.permission : nil
        // Like Mail: a chat that needs nothing from you is plain — regular title, no tint, never dimmed; a
        // finished one keeps its teal dot (all done), one that failed keeps none. Collapsed, it speaks for
        // its sub-chats too; opened, they speak for themselves.
        let quiet = attention == .read && !(collapsed && row?.subtree != .read)
        // Spins while anything in it runs: its own turn, or, collapsed, a sub-chat's.
        // Not while its answer is news (done first), nor while it asks something, whatever still runs.
        let spins = (s.isRunningWork && (attention == .working || attention == .background)) || (collapsed && (row?.subtree == .working || row?.subtree == .background))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: nested ? 8 : 10) {
                leading(spacing: nested ? 8 : 10)
                ZStack(alignment: .bottomTrailing) {
                    AgentBadge(agent: s.agent, size: nested ? 22 : 30)
                    if !quiet || s.status == .idle {
                        // No ring around it: the dot alone, on the corner of the icon.
                        // Live, as in the notch: waiting pulses, working breathes, the rest is still.
                        DotView(status: badgeStatus, reduceMotion: !live || model.ui.reduceMotion)
                            .frame(width: 9, height: 9)
                            .offset(x: -1, y: -1)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if store.isPinned(s) {
                            Image(systemName: "pin.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.tertiary)
                                .help(L.t("pinned.app"))
                        }
                        // A run of a scheduled task.
                        if s.scheduledTask != nil {
                            Image(systemName: "clock").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.tertiary)
                                .help(L.t("schedule.run"))
                        }
                        // What the chat is about; the folder is in the tooltip.
                        Text(s.displayTitle)
                            .font(.system(size: 13, weight: quiet ? .regular : .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        chevron
                        Spacer(minLength: 4)
                    }
                    statusLine
                }
                Spacer(minLength: 0)
                // Answered here only when the agent's hook waits for it; anything else opens with a click on the row.
                if waiting, permission?.replyId != nil {
                    PermissionButtons(session: s, store: store, glass: model.ui.glass)
                }
                ZStack(alignment: .trailing) {
                    if spins {
                        // How long the work has run: its own turn, or, collapsed, the longest under it.
                        // The spinner first: every time in the column ends at the same right edge.
                        HStack(spacing: 6) {
                            if live { Spinner(still: model.ui.reduceMotion).frame(width: 14, height: 14) }
                            if let t = collapsed ? row?.runningSince : s.runningSince {
                                Text(Fmt.elapsed(since: t, now: now))
                                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary)
                            }
                        }
                        .opacity(hovering ? 0 : 1)
                    } else {
                        HStack(spacing: 5) {
                            // Kept by the user: it will not leave by itself.
                            if kept {
                                Image(systemName: Self.keepIcon).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text)
                            }
                            ageLabel(attention).fixedSize(horizontal: kept, vertical: false)
                        }
                        .opacity(hovering ? 0 : 1)
                    }
                    if hovering, earlier {
                        HStack(spacing: 6) {
                            roundButton(Self.keepIcon, "putBack") { store.keep(s) }
                            roundButton("trash", "remove") { store.remove(s) }
                        }
                    }
                    if closable {
                        HStack(spacing: 2) {
                            // Only a read chat leaves by itself soon, so only that one can be kept.
                            if kept || attention == .read {
                                Button { withAnimation(model.ui.spring) { if kept { store.unkeep(s) } else { store.keep(s) } } } label: {
                                    Image(systemName: Self.keepIcon).font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(kept ? Theme.text : Theme.tertiary)
                                        .frame(width: 24, height: 24)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(L.t(kept ? "unkeep" : "keep"))
                            }
                            Button { withAnimation(model.ui.spring) { store.hide(s) } } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(Theme.tertiary)
                                    // A target bigger than the glyph, so a near miss does not open the chat instead.
                                    .frame(width: 24, height: 24, alignment: .trailing)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L.t("hide"))
                        }
                    }
                }
                .frame(width: kept ? nil : 74, alignment: .trailing)   // fixed: the Open button next to it never jumps
            }
            .padding(.vertical, 8)
            .frame(minHeight: nested ? Metrics.childRowHeight : 40)
        }
        .padding(.horizontal, 10)
        // One meaning per tint: grey — under the pointer or chosen with the keys; the status colour — something
        // for you: waits (amber) or failed unread (red) at full strength, done unread (teal) a little less; a little
        // more under the pointer.
        .background {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            let tint: (Color, Double)? = switch attention {
            case .waiting, .needsYou: (Theme.amber, 1)
            case .error: (Theme.red, 1)
            case .done: (Theme.teal, 0.75)
            default: nil
            }
            ZStack {
                if let (color, strength) = tint {
                    shape.fill(color.opacity(statusTint * strength + (selected ? 0.06 : 0)))
                } else {
                    shape.fill(Theme.highlight.opacity(selected ? 1 : 0))
                }
            }
        }
        .contentShape(Rectangle())
        // At once, like a menu: no fade in or out. Only a real change counts: a row rebuilt under a
        // pointer that did not move reports it again, and that must not take the chat chosen with the keys.
        .onHover { h in
            guard live, h != hover.wrappedValue else { return }
            hover.wrappedValue = h
            let ui = model.ui
            if h { ui.selected = s.key } else if ui.selected == s.key { ui.selected = nil }
        }
        .onTapGesture { DeepLink.open(s) }
        .help(s.cwd.map { ToolSummary.relativePath($0, cwd: nil) } ?? "")
    }

    private func roundButton(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button { withAnimation(model.ui.spring, action) } label: {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                .frame(width: 26, height: 26)
                .hudFill(Circle(), primary: false, glass: model.ui.glass)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L.t(help))
    }

    /// Keeps a chat in the list (puts it back, in "Earlier"), and marks a kept one.
    private static let keepIcon = "arrow.uturn.backward"

    /// Where a row's badge starts: like a Finder sidebar, a sub-chat sits to the right of its parent,
    /// its "└" line coming down from the middle of the parent's icon.
    static func badgeX(_ depth: Int) -> CGFloat { depth == 0 ? 0 : iconCenter(depth - 1) + 13 }
    static func iconCenter(_ depth: Int) -> CGFloat { badgeX(depth) + (depth == 0 ? 15 : 11) }

    /// For a sub-chat, the space before its badge: room for the line from its parent (drawn by the list,
    /// see `TreeLines`). A top-level chat starts at its badge.
    @ViewBuilder private func leading(spacing: CGFloat) -> some View {
        if depth > 0 { Color.clear.frame(width: Self.badgeX(depth) - spacing) }
    }

    /// Right after the title of a chat with steps, tasks or sub-chats: opens and closes them.
    @ViewBuilder private var chevron: some View {
        if let r = row, r.hasChildren {
            Button { withAnimation(model.ui.spring) { model.store.toggleExpanded(session) } } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .rotationEffect(.degrees(r.expanded ? 90 : 0))
                    .frame(width: 14, height: 20)
                    // A target bigger than the glyph (a near miss would open the chat instead), same layout.
                    .padding(5).contentShape(Rectangle()).padding(-5)
            }
            .buttonStyle(.plain)
            .help(r.expanded ? L.t("collapse") : L.t("expand"))
        }
    }

    /// The status tint of a row that has something for you: glass washes a colour out, so it takes more of
    /// it to read as that colour next to the grey of the row under the pointer.
    private var statusTint: Double { model.ui.glass ? 0.38 : 0.12 }

    /// Its plan, tasks and sub-chats are shown under it: its own row does not repeat them.
    private var expanded: Bool { row.map { $0.hasChildren && $0.expanded } ?? false }
    /// Its plan, tasks and sub-chats are hidden: its own row speaks for them.
    private var collapsed: Bool { row.map { $0.hasChildren && !$0.expanded } ?? false }

    /// A collapsed parent's dot shows the most urgent state among it and its sub-chats; opened, its own.
    private var badgeStatus: SessionStatus {
        if collapsed, let r = row, r.subtree != .read { return SessionStore.dotStatus(r.subtree) }
        return attention == .needsYou ? .waiting : attention == .background ? .background : session.status
    }

    /// How long ago: waiting — since the request (the longer the more it matters); done / error / read —
    /// since the answer or error, also when a timer will wake the chat. Rows that spin do not come here.
    @ViewBuilder private func ageLabel(_ a: SessionStore.Attention) -> some View {
        let s = session
        switch a {
        case .waiting, .needsYou, .done, .error, .read, .background:
            Text(a == .waiting ? Fmt.age(since: s.statusSince, now: now, ago: false)
                               : Fmt.age(since: s.turnEndedAt ?? s.statusSince, now: now, ago: true))
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary)
        case .working:
            EmptyView()
        }
    }

    /// Second line, by state: waiting — exactly what is asked; done — the first line of the answer;
    /// error — what broke; in the background — what kinds of work run, or when it wakes; working — the
    /// plan's current step, if any and the steps are not shown below.
    @ViewBuilder private var statusLine: some View {
        let s = session
        switch attention {
        case .waiting where s.question != nil:
            // The agent's question; answered in the agent's app (a click on the row opens it).
            Text(s.question!.text).font(.system(size: 11.5)).foregroundStyle(Theme.text.opacity(0.85))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        case .waiting:
            // What it asks permission for; else what the agent says it waits for.
            if let p = s.request, let n = p.name {
                // One line, the same for every tool: what it asks to do. What on is in the tooltip (and in the
                // event under the notch, where Allow is decided).
                Text(L.action(n)).font(.system(size: 11.5)).foregroundStyle(Theme.text.opacity(0.85)).lineLimit(1)
                    .help(p.detail ?? "")
            } else if let d = s.request?.detail {
                Text(verbatim: CommandBox.unbroken(d))
                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.text.opacity(0.85))
                    .lineLimit(1).truncationMode(.middle)
            } else {
                Text(s.message ?? s.tool ?? L.t("island.permission"))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.text.opacity(0.85)).lineLimit(1)
            }
        case .error:
            Text(s.message ?? L.t("error")).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(1)
        case .needsYou:
            Text(s.asksFor ?? "").font(.system(size: 11.5)).foregroundStyle(Theme.text.opacity(0.85)).lineLimit(1)
        case .done, .read:
            if s.status == .idle, let q = s.asksFor {
                // It asks for something: that, marked, in place of the answer's first line.
                HStack(spacing: 4) {
                    // Neutral: the chat is done; amber is only for a chat that waits for the user.
                    Image(systemName: "questionmark.circle").font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                    Text(q).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            } else if let r = s.lastReply ?? s.recap {
                Text(r).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
        case .background:
            // What it waits for: its tasks (opened, they are the rows below), a timer it set to wake it, or both.
            let tasks = s.waitedTasks
            let commands = tasks.filter(\.isCommand).count
            let work = tasks.isEmpty || expanded ? nil : L.background(agents: tasks.count - commands, commands: commands)
            let wake = s.wakeAt.map { Fmt.wake($0, every: work == nil ? s.wakeEvery : nil, now: now) }
            let line = [work, work == nil ? wake : wake.map { $0.prefix(1).lowercased() + $0.dropFirst() }].compactMap { $0 }
            if !line.isEmpty {
                Text(line.joined(separator: " · "))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
        case .working:
            // A live plan, collapsed: the step in progress and the bar; otherwise nothing (the dot and
            // spinner say it, and expanded the steps below).
            if !expanded, let p = model.store.livePlan(s) { PlanLine(plan: p, live: live, reduceMotion: model.ui.reduceMotion) }
        }
    }

}

/// A thin rotating arc: "working", without numbers. Rotated by Core Animation, so no per-frame app work.
struct Spinner: NSViewRepresentable {
    var color: Color = Theme.secondary
    /// Reduce Motion: a still arc.
    var still = false
    func makeNSView(context: Context) -> SpinnerNSView { SpinnerNSView() }
    func updateNSView(_ v: SpinnerNSView, context: Context) { v.set(color: NSColor(color), still: still) }
}

final class SpinnerNSView: NSView {
    private let arc = CAShapeLayer()
    private var still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineWidth = 1.75
        arc.lineCap = .round
        arc.strokeStart = 0
        arc.strokeEnd = 0.7
        layer?.addSublayer(arc)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        arc.frame = bounds
        arc.path = CGPath(ellipseIn: bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)
        CATransaction.commit()
        if arc.animation(forKey: "spin") == nil, !still {
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0; a.toValue = -2 * Double.pi
            a.duration = DotNSView.beat; a.repeatCount = .infinity
            // Every spinner in the same phase and on the dots' beat, wherever and whenever it appears.
            a.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: a.duration)
            arc.add(a, forKey: "spin")
        }
    }

    func set(color: NSColor, still: Bool) {
        arc.strokeColor = color.cgColor
        guard still != self.still else { return }
        self.still = still
        if still { arc.removeAnimation(forKey: "spin") } else { needsLayout = true }
    }
}

/// The tree's lines, one continuous line per parent: "├" to each of its rows and "└" to the last, and the
/// lines of the ancestors passing through on their way to a later sibling. Drawn over the whole row,
/// gaps included, so the line never breaks between rows.
private struct TreeLines: View {
    let row: SessionStore.Row

    var body: some View {
        Lines(depth: row.depth, last: row.last, rails: row.rails, chat: row.isChat, top: row.divided ? Metrics.groupGap : 0)
            .stroke(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
    }

    private struct Lines: Shape {
        let depth: Int
        let last: Bool
        let rails: [Int]
        let chat: Bool
        let top: CGFloat

        func path(in r: CGRect) -> Path {
            var p = Path()
            // A line sits under the middle of its parent's icon (the row's content starts 10 in).
            func x(_ level: Int) -> CGFloat { r.minX + SessionRow.iconCenter(level - 1) + 10 }
            let up = r.minY - Metrics.rowSpacing   // up into the gap above, to meet the row before
            for level in rails {
                p.move(to: CGPoint(x: x(level), y: up))
                p.addLine(to: CGPoint(x: x(level), y: r.maxY))
            }
            guard depth > 0 else { return p }
            let lx = x(depth), y = r.minY + top + (r.height - top) / 2
            // To just before the badge (a sub-chat) or the checklist glyph (a step or task).
            let end = r.minX + (chat ? SessionRow.badgeX(depth) + 2 : SessionRow.iconCenter(depth - 1) + 21)
            p.move(to: CGPoint(x: lx, y: up))
            if last {
                p.addLine(to: CGPoint(x: lx, y: y - 4))
                p.addQuadCurve(to: CGPoint(x: lx + 4, y: y), control: CGPoint(x: lx, y: y))
            } else {
                p.addLine(to: CGPoint(x: lx, y: r.maxY))
                p.move(to: CGPoint(x: lx, y: y))
            }
            p.addLine(to: CGPoint(x: end, y: y))
            return p
        }
    }
}
