import Foundation
import VibeNotchKit

/// Panel rows (chats nested under the chat they were spawned from) and the collapsed notch's dots.
extension SessionStore {
    /// One line of the expanded panel: a chat and how deep it is nested under the chat it was spawned from.
    struct Row: Identifiable {
        let session: AgentSession
        let depth: Int
        var hasChildren = false
        var expanded = false
        /// Most urgent state of this chat and everything spawned from it.
        var subtree: Attention = .read
        /// Since when work runs in it or under it (the earliest running turn); nil when nothing runs.
        var runningSince: Date? = nil
        /// The last row under its parent: its line ends here ("└"), otherwise it goes on ("├").
        var last = true
        /// Depths of the ancestors' lines that pass through this row on their way to a later sibling.
        var rails: [Int] = []
        /// A background task of `session`, shown nested under it like a sub-chat.
        var task: RunningTask? = nil
        /// A step of `session`'s live plan (its index and the step), nested the same way.
        var step: (index: Int, step: AgentPlan.Step)? = nil
        /// The first row of a new group under its chat (its tasks after its plan, its sub-chats after
        /// either): a hairline above it.
        var divided = false
        /// A chat row (not one of its tasks or plan steps).
        var isChat: Bool { task == nil && step == nil }
        var id: String {
            if let t = task { return "\(session.key)#\(t.id)" }
            if let st = step { return "\(session.key)#plan\(st.index)" }
            return session.key
        }
    }

    struct ProviderGroup: Identifiable, Equatable {
        var agent: String
        /// Same order as the rows in the expanded panel.
        var dots: [Dot]
        var id: String { agent }
    }

    struct Dot: Identifiable, Equatable {
        var key: String
        var status: SessionStatus
        var title: String
        var id: String { key }
    }

    /// The chats the keyboard moves through: the visible chat rows, nested ones included when shown.
    var selectableKeys: [String] { rows.filter(\.isChat).map(\.session.key) }

    /// ↓ / ↑ from `current`: from nothing, ↓ is the first chat and ↑ the last; it stops at the ends.
    static func step(_ keys: [String], from current: String?, down: Bool) -> String? {
        guard !keys.isEmpty else { return nil }
        guard let c = current, let i = keys.firstIndex(of: c) else { return down ? keys.first : keys.last }
        return keys[down ? min(i + 1, keys.count - 1) : max(i - 1, 0)]
    }

    func toggleExpanded(_ s: AgentSession) {
        if expandedParents.contains(s.key) { expandedParents.remove(s.key) } else { expandedParents.insert(s.key) }
    }

    /// The chat this one was spawned from, if VibeNotch knows it.
    func parentSession(of s: AgentSession) -> AgentSession? {
        if let h = s.parentHostId, let p = sessions.values.first(where: { $0.hostId == h }), p !== s { return p }
        if let id = s.parentId, let p = sessions["\(s.agent):\(id)"], p !== s { return p }
        return nil
    }

    static func dotStatus(_ a: Attention) -> SessionStatus {
        switch a {
        case .waiting, .needsYou: return .waiting
        case .error: return .error
        case .done, .read: return .idle
        case .working: return .working
        case .background: return .background
        }
    }

    /// Panel rows: each chat followed by the chats spawned from it. A group is ordered by its most
    /// urgent member (a waiting child lifts the whole group). If the parent is not shown (hidden,
    /// closed, finished long ago), the child simply stands on its own. A chat that waits for the user
    /// is never hidden: under a collapsed parent it is shown on its own (with the chats above it).
    var rows: [Row] {
        var all = tree
        for i in all.indices where !all[i].visible && all[i].row.isChat && attention(all[i].row.session) == .waiting {
            all[i].visible = true
            var depth = all[i].row.depth - 1
            for j in stride(from: i - 1, through: 0, by: -1) where depth >= 0 && all[j].row.isChat && all[j].row.depth == depth {
                all[j].visible = true
                depth -= 1
            }
        }
        return Self.linked(all.filter(\.visible).map(\.row))
    }

    /// The tree's lines over the rows shown: a row ends its parent's line ("└") when no row of its depth
    /// follows before a shallower one; the lines of earlier depths that go on pass through it. A hairline
    /// only between groups that are both shown.
    static func linked(_ rows: [Row]) -> [Row] {
        var rows = rows
        var goesOn: [Int: Bool] = [:]
        for i in rows.indices.reversed() {
            let d = rows[i].depth
            rows[i].last = !(goesOn[d] ?? false)
            rows[i].rails = (1..<max(d, 1)).filter { goesOn[$0] ?? false }
            goesOn = goesOn.filter { $0.key < d }
            goesOn[d] = true
        }
        for i in rows.indices where rows[i].divided {
            rows[i].divided = i > 0 && rows[i - 1].depth >= rows[i].depth
        }
        return rows
    }

    /// Shown sessions in panel order, sub-chats included even when collapsed.
    var visible: [AgentSession] { tree.filter { $0.row.isChat }.map(\.row.session) }

    /// The whole tree in panel order, with each row's visibility (all ancestors expanded).
    private var tree: [(row: Row, visible: Bool)] {
        let list = shown
        let byKey = Dictionary(uniqueKeysWithValues: list.map { ($0.key, $0) })
        let byHost = Dictionary(list.compactMap { s in s.hostId.map { ($0, s) } }, uniquingKeysWith: { a, _ in a })
        func parent(of s: AgentSession) -> AgentSession? {
            if let h = s.parentHostId, let p = byHost[h], p !== s { return p }
            if let id = s.parentId, let p = byKey["\(s.agent):\(id)"], p !== s { return p }
            return nil
        }
        var children: [String: [AgentSession]] = [:]
        var roots: [AgentSession] = []
        for s in list {
            if let p = parent(of: s) { children[p.key, default: []].append(s) } else { roots.append(s) }
        }
        // Best (most urgent) rank and latest activity within a subtree.
        var memo: [String: (rank: Int, activity: Date)] = [:]
        func score(_ s: AgentSession, _ seen: Set<String> = []) -> (rank: Int, activity: Date) {
            if let m = memo[s.key] { return m }
            var r = (rank: rank(s), activity: s.lastActivityAt)
            for c in children[s.key] ?? [] where !seen.contains(c.key) {
                let cs = score(c, seen.union([s.key]))
                r = (min(r.rank, cs.rank), max(r.activity, cs.activity))
            }
            memo[s.key] = r
            return r
        }
        // Waiting → unread → working → read; pinned chats first within the same state.
        _ = orderTick
        let now = Date()
        let holding = now.timeIntervalSince(heldOrder.at) < orderHold
        func before(_ a: AgentSession, _ b: AgentSession) -> Bool {
            let sa = score(a), sb = score(b)
            if sa.rank != sb.rank { return sa.rank < sb.rank }
            let pa = isPinned(a), pb = isPinned(b)
            if pa != pb { return pa }
            return sa.activity > sb.activity
        }
        // While the order is held, the chats already shown keep the slots they had, in their old order;
        // a new one takes its own place among them.
        func ordered(_ list: [AgentSession]) -> [AgentSession] {
            var out = list.sorted(by: before)
            guard holding else { return out }
            let slots = out.indices.filter { heldOrder.index[out[$0].key] != nil }
            let held = slots.map { out[$0] }.sorted { heldOrder.index[$0.key]! < heldOrder.index[$1.key]! }
            for (slot, s) in zip(slots, held) { out[slot] = s }
            return out
        }
        func descendants(_ s: AgentSession, _ seen: Set<String> = []) -> [AgentSession] {
            ordered(children[s.key] ?? []).filter { !seen.contains($0.key) }
                .flatMap { [$0] + descendants($0, seen.union([s.key])) }
        }
        var out: [(row: Row, visible: Bool)] = []
        var placed = Set<String>()
        func emit(_ s: AgentSession, _ depth: Int, _ visible: Bool, divided: Bool = false) {
            guard placed.insert(s.key).inserted else { return }
            let kids = ordered(children[s.key] ?? [])
            let tasks = s.waitedTasks
            let plan = livePlan(s)?.steps ?? []
            let desc = kids.isEmpty ? [] : descendants(s)
            // A waiting sub-chat is always shown itself: its parent does not speak for it.
            let best = desc.map(attention).filter { $0 != .waiting }.reduce(attention(s), min)
            let isOpen = expandedParents.contains(s.key)
            let since = ([s] + desc).filter(\.isRunningWork).compactMap(\.turnStartedAt).min()
            out.append((Row(session: s, depth: depth, hasChildren: !kids.isEmpty || !tasks.isEmpty || !plan.isEmpty, expanded: isOpen, subtree: best,
                            runningSince: since, divided: divided), visible))
            // The chat's own work right under it — its plan, then its background tasks — then the chats
            // spawned from it; each group after the first starts with a hairline.
            let open = visible && isOpen
            for (i, st) in plan.enumerated() { out.append((Row(session: s, depth: depth + 1, step: (i, st)), open)) }
            for (i, t) in tasks.enumerated() {
                out.append((Row(session: s, depth: depth + 1, task: t, divided: i == 0 && !plan.isEmpty), open))
            }
            for (i, c) in kids.enumerated() { emit(c, depth + 1, open, divided: i == 0 && !(plan.isEmpty && tasks.isEmpty)) }
        }
        for r in ordered(roots) { emit(r, 0, true) }
        for s in list where !placed.contains(s.key) { emit(s, 0, true) }  // cycles, just in case
        holdOrder(out.filter(\.row.isChat).map(\.row.session.key), now: now, holding: holding)
        return out
    }

    /// Remembers the order shown. A new order starts a hold; once it runs out the rows are sorted
    /// afresh once, so a change that waited is shown.
    private func holdOrder(_ keys: [String], now: Date, holding: Bool) {
        guard orderHold > 0 else { return }
        let index = Dictionary(keys.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        if index != heldOrder.index { heldOrder = (index, holding ? heldOrder.at : now) }
        guard now.timeIntervalSince(heldOrder.at) < orderHold, !orderRecheckDue else { return }
        orderRecheckDue = true
        let due = heldOrder.at.addingTimeInterval(orderHold).timeIntervalSince(now)
        DispatchQueue.main.asyncAfter(deadline: .now() + due + 0.05) { [weak self] in
            guard let self else { return }
            orderRecheckDue = false
            orderTick &+= 1
        }
    }

    private func rank(_ s: AgentSession) -> Int {
        switch attention(s) {
        case .waiting: return 0
        case .needsYou, .error, .done: return 1
        case .working, .background: return 2
        case .read: return 3
        }
    }

    /// At most two providers, in the order they became active; stable while both stay active.
    /// One dot per top-level chat, coloured by the most urgent state in it and its sub-chats
    /// (waiting > error > working > done-unread). Read chats have no dot.
    var providerGroups: [ProviderGroup] {
        var dots: [(agent: String, dot: Dot, activity: Date)] = []
        var current: (root: AgentSession, best: Attention, activity: Date)?
        func flush() {
            guard let c = current, c.best != .read else { return }
            dots.append((c.root.agent, Dot(key: c.root.key, status: Self.dotStatus(c.best), title: c.root.displayTitle), c.activity))
        }
        for r in tree.map(\.row) where r.isChat {
            let a = attention(r.session)
            if r.depth == 0 {
                flush()
                current = (r.session, a, r.session.lastActivityAt)
            } else if let c = current {
                current = (c.root, min(c.best, a), max(c.activity, r.session.lastActivityAt))
            }
        }
        flush()
        let active = Set(dots.map(\.agent))
        providerOrder.removeAll { !active.contains($0) }
        for d in dots.sorted(by: { $0.activity < $1.activity }) where !providerOrder.contains(d.agent) {
            providerOrder.append(d.agent)
        }
        return providerOrder.prefix(2).map { agent in
            ProviderGroup(agent: agent, dots: dots.filter { $0.agent == agent }.map(\.dot))
        }
    }
}
