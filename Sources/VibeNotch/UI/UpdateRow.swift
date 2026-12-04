import SwiftUI

/// A newer VibeNotch, in one line at the bottom of the panel: the mascot (nothing here is about the agents),
/// the version and Update. No colour: it is not an agent's status. While Homebrew works, it says so.
struct UpdateRow: View {
    let updates: Updates

    var body: some View {
        HStack(spacing: 8) {
            Mascot(eyes: .happy, width: 18)
            if updates.updating {
                Text(L.t("update.updating")).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                Spacer(minLength: 8)
                Spinner(still: mascotStill).frame(width: 14, height: 14)
            } else if let v = updates.available {
                Text(String(format: L.t("update.available"), v)).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                SmallButton(title: L.t("update.button")) { updates.update() }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: MacRow.lineHeight)
        .background(BottomTile())
    }
}
