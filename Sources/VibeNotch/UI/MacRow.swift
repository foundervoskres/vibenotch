import SwiftUI

/// The Mac in one line at the bottom of the panel: CPU, memory, heat only when it is real, the number
/// of open ports. A click opens what uses the Mac and the ports; the panel closes it again.
struct MacRow: View {
    let model: AppModel

    // Fixed heights: the panel's measuring twin knows the size without live data.
    static let lineHeight: CGFloat = 32
    private static let titleHeight: CGFloat = 14
    private static let lineGap: CGFloat = 8
    private static let loadRow: CGFloat = 26
    private static let portRow: CGFloat = 26
    /// More ports than this scroll.
    private static let maxPortRows = 6

    /// The lines under the named ones: the user's other apps, and macOS itself (the CPU the Mac reports beyond
    /// all the user's processes; its memory cannot be had that way: an app's memory counts what is compressed
    /// or on disk, the Mac's does not). Each only when it weighs something; none before the first sample.
    struct Rest: Identifiable { let id: String; let name: String; let symbol: String; let cpu: Double; var memory: Double? = nil }
    static func rest(_ model: AppModel) -> [Rest] {
        let p = model.processes, sys = model.system
        guard p.mine.count > 0 else { return [] }
        var out: [Rest] = []
        if p.others.count > 0, p.others.cpu >= 0.01 || p.others.memory >= 0.1 * 1_073_741_824 {
            out.append(Rest(id: "others", name: L.otherApps, symbol: "square.stack",
                            cpu: p.others.cpu, memory: p.others.memory))
        }
        let cpu = sys.cpu - p.mine.cpu
        if cpu >= 0.01 { out.append(Rest(id: "macos", name: "macOS", symbol: "apple.logo", cpu: cpu)) }
        return out
    }

    /// Lines in "What's loading your Mac": the named ones (an empty list still has its one quiet line)
    /// and the rest.
    static func loadLines(_ model: AppModel) -> Int { max(1, model.processes.top.count) + rest(model).count }

    /// `loads`: lines in "What's loading your Mac" (`loadLines`).
    static func height(open: Bool, ports: Int, loads: Int) -> CGFloat {
        guard open else { return lineHeight }
        let rows = CGFloat(max(1, loads))
        let columns = titleHeight + lineGap + rows * loadRow + (rows - 1) * 2
        let n = min(ports, maxPortRows)
        let portList = ports == 0 ? 0 : 14 + titleHeight + lineGap + CGFloat(n) * portRow + CGFloat(max(0, n - 1)) * 2
        return lineHeight + 0.5 + 10 + columns + portList + 12
    }

    private let hover = State(initialValue: false)

    var body: some View {
        let ui = model.ui
        let hot = model.system.isHot
        VStack(spacing: 0) {
            Button(action: model.toggleMac) { line(hot: hot, open: ui.macOpen).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .onHover { hover.wrappedValue = $0 }
                .help(L.t("mac.details"))
            if ui.macOpen {
                details
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.15).delay(0.08)),
                                            removal: .opacity.animation(.easeIn(duration: 0.07))))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(BottomTile(hover: hover.wrappedValue, tint: hot ? Theme.red : nil))
    }

    // MARK: The line

    private func line(hot: Bool, open: Bool) -> some View {
        let sys = model.system
        let tint: Color? = hot ? Theme.red : nil
        let ports = model.ports.ports.count
        return HStack(spacing: 14) {
            Metric(value: sys.cpu, color: Theme.load(sys.cpu), label: L.t("cpu"), tint: tint)
            // Memory in GB while there is enough. When it is short the number says nothing (it stops near the Mac's
            // size, the rest is compressed or on disk): a word instead, and a red ring.
            let low = sys.memoryLow
            Metric(value: sys.memoryFraction, color: low ? Theme.red : Theme.gauge,
                   label: low ? nil : L.t("memory"), tint: tint, text: low ? L.t("memory.low") : Fmt.bytes(sys.memoryUsed))
            if hot {
                HStack(spacing: 6) {
                    // Too much at once: the mascot screws its eyes shut.
                    Mascot(eyes: .squint, width: 18, fill: .black)
                    Text(L.t("mac.hot")).font(.system(size: 12, weight: .semibold))
                    if let top = model.processes.hottest {
                        Text(String(format: L.t("mac.hottest"), top)).font(.system(size: 12)).opacity(0.8)
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
                .foregroundStyle(Theme.red)
            }
            Spacer(minLength: 8)
            if ports > 0 {
                Text(L.ports(ports)).font(.system(size: 12)).foregroundStyle(tint ?? Theme.secondary).fixedSize()
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint ?? Theme.secondary)
                .rotationEffect(.degrees(open ? 180 : 0))
        }
        .padding(.horizontal, 12)
        .frame(height: Self.lineHeight)
    }

    // MARK: Details

    private var details: some View {
        let top = model.processes.top
        let rest = Self.rest(model)
        let lines = Self.loadLines(model)
        let ports = model.ports.ports
        return VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.horizontal, 12)
            VStack(alignment: .leading, spacing: Self.lineGap) {
                title(L.t("mac.loading"))
                // Lines keep their identity: one that moves glides to its new place with the panel's spring.
                VStack(alignment: .leading, spacing: 2) {
                    if top.isEmpty {
                        // Nothing to do: the mascot dozes.
                        HStack(spacing: 10) {
                            Mascot(eyes: .asleep, width: 18).frame(width: 20, height: 20)   // in the icons' column
                            Text(L.t("mac.nothing")).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                        }
                        .frame(height: Self.loadRow).transition(.opacity)
                    }
                    ForEach(top) { g in LoadLine(group: g, store: model.store).frame(height: Self.loadRow).transition(.opacity) }
                    ForEach(rest) { r in RestLine(rest: r).frame(height: Self.loadRow).transition(.opacity) }
                }
                .frame(height: CGFloat(lines) * Self.loadRow + CGFloat(max(0, lines - 1)) * 2, alignment: .top)
                .animation(model.ui.spring, value: top.map(\.id))
            }
            .padding(.top, 10)
            if !ports.isEmpty {
                VStack(alignment: .leading, spacing: Self.lineGap) {
                    title(L.t("mac.ports"))
                    let list = VStack(spacing: 2) { ForEach(ports) { PortLine(port: $0, ports: model.ports) } }
                    if ports.count > Self.maxPortRows {
                        ScrollView { list.fadesWhereItScrolls() }.scrollIndicators(.never)
                            .frame(height: CGFloat(Self.maxPortRows) * Self.portRow + CGFloat(Self.maxPortRows - 1) * 2)
                    } else {
                        list
                    }
                }
                .padding(.top, 14)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
            .frame(height: Self.titleHeight)
    }
}

/// The tile of the rows at the bottom of the panel (Mac, scheduled tasks). Tinted only for a status.
struct BottomTile: View {
    var hover = false
    var tint: Color? = nil
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        shape.fill(tint.map { $0.opacity(0.12) } ?? (hover ? Color.white.opacity(0.1) : Theme.tileFill))
            .overlay(shape.strokeBorder(tint.map { $0.opacity(0.35) } ?? Theme.hairline, lineWidth: 0.5))
    }
}

/// A mini ring with its label: "CPU 7%"; or with words alone: "Memory low".
private struct Metric: View {
    var value: Double
    var color: Color
    var label: String?
    /// Red while the Mac runs hot.
    var tint: Color?
    /// The value as words ("19.7 GB"); else the share ("85%").
    var text: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Ring(value: value, color: tint ?? color, lineWidth: 2.5)
                .frame(width: 14, height: 14)
            // No rolling digits (numericText): measured, they grew the glyph cache by ~20 MB.
            // The ring moves instead.
            (Text(label.map { $0 + " " } ?? "").foregroundStyle(tint ?? Theme.secondary)
                + Text(verbatim: text ?? "\(Int((value * 100).rounded()))%").foregroundStyle(tint ?? Theme.text))
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                .lineLimit(1).fixedSize()
        }
    }
}

/// A chat (its agent's icon, its title; a click opens it) or an app (its icon, its name), and on the right
/// "10% · 7.3 GB": each value in plain text from its floor up, quieter below it. No status color: this is
/// load, not a chat's state.
private struct LoadLine: View {
    let group: ProcessMonitor.Group
    let store: SessionStore

    var body: some View {
        let g = group
        HStack(spacing: 10) {
            Group {
                if let agent = g.agent {
                    AgentBadge(agent: agent, size: 20)
                } else if let path = g.appPath {
                    Image(nsImage: AppIcons.icon(app: path)).resizable().interpolation(.high)
                } else {
                    Image(systemName: "app.dashed").font(.system(size: 15)).foregroundStyle(Theme.secondary)
                }
            }
            .frame(width: 20, height: 20)
            Text(g.name).font(.system(size: 12)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            (Text(verbatim: "\(Int((g.cpu * 100).rounded()))%")
                .foregroundStyle(g.cpu >= ProcessMonitor.cpuFloor ? Theme.text : Theme.secondary)
             + Text(verbatim: g.memory > 0 ? " · " : "").foregroundStyle(Theme.tertiary)
             + Text(g.memory > 0 ? Fmt.bytes(g.memory) : "")   // none: its processes ended between two samples
                .foregroundStyle(g.memory >= ProcessMonitor.memoryFloor ? Theme.text : Theme.secondary))
                .font(.system(size: 11.5)).monospacedDigit().lineLimit(1).fixedSize()
        }
        // A chat's line still opens it on a click; nothing lights up under the pointer (it is a list to read).
        .contentShape(Rectangle())
        .onTapGesture { if let key = g.chat, let s = store.session(key) { DeepLink.open(s) } }
    }
}

/// The rest of the load, quieter than the named lines: "Other apps" and "macOS".
private struct RestLine: View {
    let rest: MacRow.Rest

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: rest.symbol).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                .frame(width: 20, height: 20)
            Text(rest.name).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Text(verbatim: "\(Int((rest.cpu * 100).rounded()))%" + (rest.memory.map { " · " + Fmt.bytes($0) } ?? ""))
                .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.secondary).lineLimit(1).fixedSize()
        }
    }
}

/// ":5173  vite · Checkout redesign" with Open and Stop (Stop asks first).
/// ":4430  [agent] vite my-app" and, quiet on the right, how long it runs and its memory; pointed at,
/// those give way to Open (not for a database) and Stop. The command, pid and chat are in the tooltip.
private struct PortLine: View {
    let port: ListeningPort
    let ports: PortsModel
    private let hover = State(initialValue: false)

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: ":\(port.port)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .foregroundStyle(Theme.text).fixedSize()
                .frame(minWidth: 46, alignment: .leading)
            // An agent's chat started it: its agent's mark (who, at a glance; the chat is in the tooltip).
            if let agent = port.taskKey?.split(separator: ":").first { AgentBadge(agent: String(agent), size: 13) }
            Text(port.name.isEmpty ? port.process : port.name).font(.system(size: 12)).foregroundStyle(Theme.text)
                .lineLimit(1).layoutPriority(1)
            if let p = port.project {
                Text(p).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 6)
            if hover.wrappedValue {
                if !port.service { SmallButton(title: L.t("open")) { ports.open(port) } }
                if port.stoppable { SmallButton(title: L.t("port.stop")) { ports.confirmStop(port) } }
            } else {
                Text(meta).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.tertiary).lineLimit(1).fixedSize()
            }
        }
        .frame(height: 26)
        .contentShape(Rectangle())
        .onHover { hover.wrappedValue = $0 }
        .help(tooltip)
        // Without a pointer (VoiceOver): the row reads as one and offers Open and Stop as its actions.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(":\(port.port) \(port.name.isEmpty ? port.process : port.name) \(port.project ?? "") \(meta)")
        .accessibilityAction(named: L.t("open")) { if !port.service { ports.open(port) } }
        .accessibilityAction(named: L.t("port.stop")) { if port.stoppable { ports.confirmStop(port) } }
    }

    private var meta: String {
        [port.startedAt.map { Fmt.uptime(since: $0, now: Date()) }, port.memory > 0 ? Fmt.bytes(port.memory) : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var tooltip: String {
        ["\(port.service ? "" : "http://")localhost:\(port.port)", port.command ?? port.process, "pid \(port.pid)", port.chat]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct SmallButton: View {
    let title: String
    let action: () -> Void
    private let hover = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text)
                .padding(.horizontal, 9).frame(height: 20)
                .hudFill(Capsule(), primary: false, glass: false, hover: hover.wrappedValue)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover.wrappedValue = $0 }
    }
}
