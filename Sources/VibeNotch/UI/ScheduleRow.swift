import SwiftUI
import VibeNotchKit

/// Claude's scheduled tasks in one line at the bottom of the panel, like the Mac row: the next run (or how
/// many run now), a red dot if a task's last run failed, an amber one if it waits for the user. A click
/// lists the tasks, each a row like a chat's: its icon and dot, its name, what its last run came to. A task
/// opens its page in Claude's Scheduled section; its chevron opens its latest runs under it, nested like a
/// chat's tasks. The schedule is Claude's own; the next run is "~": Claude starts a run a few minutes after the
/// scheduled time, by an amount it does not tell.
struct ScheduleRow: View {
    let model: AppModel

    private static let taskRow: CGFloat = 46
    private static var runRow: CGFloat { Metrics.taskRowHeight }
    /// The list scrolls beyond this height (five tasks).
    private static let maxHeight = 5 * taskRow
    /// Runs shown under an opened task.
    static let runLimit = 5

    /// The open list: each task, and under an opened one its latest runs.
    private static func listHeight(_ model: AppModel) -> CGFloat {
        model.store.shownTasks().reduce(0) { h, t in
            h + taskRow + (model.ui.openTasks.contains(t.id) ? CGFloat(model.store.runs(of: t.id, limit: runLimit).count) * runRow : 0)
        }
    }

    static func height(model: AppModel) -> CGFloat {
        guard model.ui.scheduleOpen else { return MacRow.lineHeight }
        return MacRow.lineHeight + 0.5 + 6 + min(listHeight(model), maxHeight) + 8
    }

    private let hover = State(initialValue: false)

    var body: some View {
        let ui = model.ui
        let store = model.store
        let now = Date()
        let tasks = store.shownTasks(now: now)
        let running = tasks.filter { store.isRunning($0.id) }.count
        VStack(spacing: 0) {
            Button { withAnimation(ui.spring) { ui.scheduleOpen.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clock").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                    HStack(spacing: 0) {
                        Text(L.t("schedule.title")).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                        Text(summary(tasks, running: running, now: now))
                            .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                    .lineLimit(1)
                    // A task whose last run failed: a red dot; one whose last run waits for the user: amber.
                    // Either goes out once that run was opened.
                    let news = tasks.compactMap { store.lastRunNews($0.id) }
                    if news.contains(.failed) {
                        StatusDot(color: Theme.red).help(L.t("schedule.failed"))
                    } else if news.contains(.needsYou) || news.contains(.waiting) {
                        StatusDot(color: Theme.amber).help(L.t("schedule.needsYou"))
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(ui.scheduleOpen ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .frame(height: MacRow.lineHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover.wrappedValue = $0 }

            if ui.scheduleOpen {
                VStack(spacing: 0) {
                    Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.horizontal, 10)
                    let list = VStack(spacing: 0) {
                        ForEach(tasks) { t in
                            let runs = store.runs(of: t.id, limit: Self.runLimit)
                            let open = ui.openTasks.contains(t.id) && !runs.isEmpty
                            TaskLine(task: t, runs: runs, open: open, model: model, now: now)
                            if open {
                                ForEach(Array(runs.enumerated()), id: \.element.id) { i, r in
                                    RunLine(run: r, last: i == runs.count - 1, model: model, now: now)
                                        .clearOfTheFade(r.id)
                                        .transition(.opacity)
                                }
                            }
                        }
                    }
                    Group {
                        if Self.listHeight(model) > Self.maxHeight {
                            ScrollViewReader { proxy in
                                ScrollView { list.fadesWhereItScrolls() }.scrollIndicators(.never).frame(height: Self.maxHeight)
                                    // A task opened near the bottom: its runs come into view, not under the edge.
                                    .onChange(of: ui.openTasks) { old, new in
                                        guard let id = new.subtracting(old).first,
                                              let last = store.runs(of: id, limit: Self.runLimit).last else { return }
                                        // Once the new rows are laid out: before, it would stop short of them.
                                        DispatchQueue.main.async { withAnimation(ui.spring) { proxy.scrollTo(ScrollFade.Row(id: last.id)) } }
                                    }
                            }
                        } else {
                            list
                        }
                    }
                    .padding(.top, 6)
                }
                .padding(.horizontal, 2)   // the rows add 8: their icons stand under the chats'
                .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.15).delay(0.08)),
                                        removal: .opacity.animation(.easeIn(duration: 0.07))))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(BottomTile(hover: hover.wrappedValue))
    }

    /// " · 1 running", else " · next tomorrow ~12:00", else nothing.
    private func summary(_ tasks: [ScheduledTask], running: Int, now: Date) -> String {
        if running > 0 { return " · " + L.running(running) }
        guard let next = tasks.compactMap({ $0.next(after: now) }).min() else { return "" }
        return " · " + L.t("schedule.nextOne") + " " + Fmt.nextRun(next, now: now)
    }

    fileprivate static var height: CGFloat { taskRow }
    fileprivate static var childHeight: CGFloat { runRow }
}

/// A task, as a chat's row: the agent's icon, with a dot only while it runs or its last run has news for you
/// (waits for you now, failed, needs you; until opened), its name and the chevron of its runs, and when. The
/// second line is its schedule and next run while all is well; else what is going on: running, what the run
/// waits for, or what it came to. A click opens its page in Claude.
private struct TaskLine: View {
    let task: ScheduledTask
    let runs: [SessionStore.ScheduledRun]
    let open: Bool
    let model: AppModel
    let now: Date
    private let hover = State(initialValue: false)

    var body: some View {
        let running = model.store.isRunning(task.id)   // waiting for you included
        let waiting = runs.first?.result == .waiting
        let news = running ? nil : model.store.lastRunNews(task.id)
        let dot: SessionStatus? = waiting ? .waiting : running ? .working : news.map { $0 == .failed ? .error : .waiting }
        let line = waiting ? runs.first.flatMap { $0.text.isEmpty ? nil : $0.text } ?? L.t("island.permission")
            : running ? L.t("schedule.runningNow")
            : news != nil ? runs.first?.text ?? schedule
            : schedule ?? runs.first?.text
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                AgentBadge(agent: AgentInfo.claude, size: 30)
                if let dot {
                    DotView(status: dot, reduceMotion: model.ui.reduceMotion).frame(width: 9, height: 9).offset(x: -1, y: -1)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(task.title).font(.system(size: 13, weight: dot == nil ? .regular : .semibold))
                        .foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
                    if !runs.isEmpty { chevron }
                }
                if let line, !line.isEmpty {
                    Text(line).font(.system(size: 11.5))
                        .foregroundStyle(waiting || news == .needsYou ? Theme.text.opacity(0.85) : Theme.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if running, !waiting { Spinner(still: model.ui.reduceMotion).frame(width: 14, height: 14).padding(.trailing, -4) }
            // Waiting: since it waits, as its chat's row. Running: since its chat's turn began, or (that start not
            // seen, e.g. after a restart) since the run's chat was created.
            let latest = running && !waiting ? model.store.latestRun(task.id) : nil
            if let at = waiting ? runs.first?.at : running ? latest?.session?.turnStartedAt ?? latest?.state?.startedAt : runs.first?.at ?? task.lastRunAt {
                Text(waiting ? Fmt.age(since: at, now: now, ago: false) : running ? Fmt.elapsed(since: at, now: now) : Fmt.age(since: at, now: now, ago: true))
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: ScheduleRow.height)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.highlight.opacity(hover.wrappedValue ? 1 : 0)))
        .contentShape(Rectangle())
        .onHover { hover.wrappedValue = $0 }
        .onTapGesture { DeepLink.openScheduledTask(task.id) }
        .help([schedule == line ? nil : schedule, L.t("schedule.openTask")].compactMap { $0 }.joined(separator: "\n"))
    }

    private var chevron: some View {
        Button {
            withAnimation(model.ui.spring) {
                if open { model.ui.openTasks.remove(task.id) } else { model.ui.openTasks.insert(task.id) }
            }
        } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .rotationEffect(.degrees(open ? 90 : 0))
                .frame(width: 14, height: 16)
                // A target bigger than the glyph (a near miss would open the task instead), same layout.
                .padding(5).contentShape(Rectangle()).padding(-5)
        }
        .buttonStyle(.plain)
        .help(open ? L.t("collapse") : L.t("expand"))
    }

    /// "Daily at 12:00 · next tomorrow ~12:00"; a form without words — only the next run; a one-off —
    /// "One-off · Nov 25, 9:30".
    private var schedule: String? {
        if !task.repeats { return task.fireAt.map(Fmt.oneOff) }
        let next = task.next(after: now).map { L.t("schedule.next") + " " + Fmt.nextRun($0, now: now) }
        let parts = [task.cron?.text, next].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A run under its task, like a chat's finished step: a grey glyph for how it ended (the spinner while it
/// runs), one line of what came of it, and when. No colour: the task's own dot has it. A click opens the run.
private struct RunLine: View {
    let run: SessionStore.ScheduledRun
    let last: Bool
    let model: AppModel
    let now: Date
    private let hover = State(initialValue: false)

    var body: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 12).padding(.leading, SessionRow.iconCenter(0) - 1)
            Group {
                switch run.result {
                case .running: Spinner(still: model.ui.reduceMotion)
                case .done: Image(systemName: "checkmark.circle").font(.system(size: 11))
                case .needsYou, .waiting: Image(systemName: "exclamationmark.circle").font(.system(size: 11))
                case .failed: Image(systemName: "xmark.circle").font(.system(size: 11))
                }
            }
            .foregroundStyle(Theme.secondary)
            .frame(width: 12, height: 12)
            Text(run.result == .running ? L.t("schedule.runningNow") : run.text)
                .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if let at = run.at {
                Text(run.result == .waiting ? Fmt.age(since: at, now: now, ago: false) : run.result == .running ? Fmt.elapsed(since: at, now: now) : Fmt.age(since: at, now: now, ago: true))
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: ScheduleRow.childHeight)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.highlight.opacity(hover.wrappedValue ? 1 : 0)))
        .overlay {
            Branch(last: last).stroke(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onHover { hover.wrappedValue = $0 }
        .onTapGesture { model.store.openRun(run.id) }
        .help(L.t("schedule.openRun"))
    }

    /// From under the middle of the task's icon, as under a chat's (the last one turns the corner).
    private struct Branch: Shape {
        let last: Bool
        func path(in r: CGRect) -> Path {
            var p = Path()
            let x = r.minX + 8 + SessionRow.iconCenter(0), y = r.midY
            p.move(to: CGPoint(x: x, y: r.minY))
            if last {
                p.addLine(to: CGPoint(x: x, y: y - 4))
                p.addQuadCurve(to: CGPoint(x: x + 4, y: y), control: CGPoint(x: x, y: y))
            } else {
                p.addLine(to: CGPoint(x: x, y: r.maxY))
                p.move(to: CGPoint(x: x, y: y))
            }
            p.addLine(to: CGPoint(x: x + 11, y: y))
            return p
        }
    }
}
