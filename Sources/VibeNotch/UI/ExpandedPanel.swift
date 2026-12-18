import AppKit
import VibeNotchKit
import SwiftUI

// MARK: - Expanded

struct ExpandedContent: View {
    let model: AppModel
    /// false: the measuring twin — same layout, placeholders instead of live data.
    let live: Bool

    var body: some View {
        let ui = model.ui
        let tasks = model.store.shownTasks().count
        let showMac = !model.ports.ports.isEmpty || model.system.isBusy
        let macHeight = MacRow.height(open: ui.macOpen, ports: model.ports.ports.count, loads: MacRow.loadLines(model))
        let update = model.updates.available != nil
        // The sections below keep their height; the list takes what is left, so the panel always fits.
        let below = (tasks > 0 ? ScheduleRow.height(model: model) + 10 : 0) + (showMac ? macHeight + 10 : 0)
            + (update ? MacRow.lineHeight + 10 : 0)
        let room = Metrics.panelLimit - max(ui.notchHeight, 30) - 10 - below - 16
        VStack(alignment: .leading, spacing: 10) {
            Header(model: model, live: live)
                .frame(height: max(ui.notchHeight, 30))
            SessionList(model: model, live: live, room: room)
            // Only when Claude has scheduled tasks that will still run (or run now).
            if tasks > 0 {
                Group { if live { ScheduleRow(model: model) } else { Color.clear } }
                    .frame(height: ScheduleRow.height(model: model), alignment: .top)
            }
            // Only when it has something to say: ports your dev servers listen on, or a Mac that is busy.
            if showMac {
                Group { if live { MacRow(model: model) } else { Color.clear } }
                    .frame(height: macHeight, alignment: .top)
            }
            // Only when a newer VibeNotch is out.
            if update {
                Group { if live { UpdateRow(updates: model.updates) } else { Color.clear } }
                    .frame(height: MacRow.lineHeight)
            }
        }
        .padding(.horizontal, 14 + ui.earRadius)
        .padding(.bottom, 16)
    }
}

/// While the panel is closed, its parts render cheap placeholders of the same size
/// (so the height is known in advance) and do not observe live data.
///
/// The top row of the open panel. Under the notch it holds only the lock (left edge) and settings
/// (right edge): the provider marks and dots between them are the collapsed notch itself, drawn by
/// the root view. In the menu-bar dropdown the same marks and dots as the status item sit in the middle.
struct Header: View {
    let model: AppModel
    let live: Bool

    private let buttonSide: CGFloat = 28

    var body: some View {
        let ui = model.ui
        let menu = ui.placement == .menubar
        let groups = live ? model.store.providerGroups : []
        let free = sideRoom(groups, menu: menu)
        ZStack {
            if menu && !groups.isEmpty {
                MenuBarGroups(groups: groups, reduceMotion: ui.reduceMotion)
            }
            HStack(spacing: 0) {
                lock(ui).frame(width: free, alignment: .leading)
                Spacer(minLength: 0)
                CircleButton(symbol: "gearshape", glass: ui.glass, help: L.t("settings"), action: model.openSettings)
            }
        }
    }

    /// The lock: filled while the panel stays open.
    private func lock(_ ui: NotchUIState) -> some View {
        CircleButton(symbol: ui.pinned ? "lock.fill" : "lock.open", active: ui.pinned, glass: ui.glass,
                     help: ui.pinned ? L.t("unpin.panel") : L.t("pin.panel"), action: model.togglePinned)
    }

    /// Width from the panel's content edge to the first mark or dot of the top row (minus a gap).
    private func sideRoom(_ groups: [SessionStore.ProviderGroup], menu: Bool) -> CGFloat {
        let ui = model.ui
        let inset = 14 + ui.earRadius   // ExpandedContent's horizontal padding
        let gap: CGFloat = 10
        var firstX: CGFloat
        if menu {
            let w = groups.isEmpty ? 0 : MenuBarLabel.width(for: groups) - 2 * MenuBarLabel.pad
            firstX = (ui.expandedOuterWidth - w) / 2
        } else {
            let l = CollapsedWings.layout(groups, apps: model.store.runningAgents.count, ui: ui)
            let inWings = (l.markX + l.dotsX).min() ?? ui.collapsedWidth / 2
            firstX = (ui.expandedOuterWidth - ui.collapsedWidth) / 2 + inWings
        }
        return max(buttonSide, firstX - inset - gap)
    }
}
