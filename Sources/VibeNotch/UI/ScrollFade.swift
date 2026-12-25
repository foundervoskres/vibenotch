import SwiftUI

extension View {
    /// On the content of a scroll view: it fades out at an edge with more behind it, and only there. The nearer
    /// the end of the list, the weaker, so at the end nothing is dimmed and nothing blinks.
    func fadesWhereItScrolls() -> some View {
        mask {
            GeometryReader { g in
                let shown = g.bounds(of: .scrollView(axis: .vertical)) ?? CGRect(origin: .zero, size: g.size)
                VStack(spacing: 0) {
                    ScrollFade.edge(hidden: shown.minY, from: .top)
                    Color.black
                    ScrollFade.edge(hidden: g.size.height - shown.maxY, from: .bottom)
                }
                .frame(height: shown.height)
                .offset(y: shown.minY)
            }
        }
    }

    /// A row to scroll to (by `ScrollFade.Row`): with room around it, so it does not end up in the fade.
    func clearOfTheFade<ID: Hashable>(_ id: ID) -> some View {
        background {
            Color.clear.id(ScrollFade.Row(id: id)).padding(.vertical, -ScrollFade.height).allowsHitTesting(false)
        }
    }
}

enum ScrollFade {
    struct Row<ID: Hashable>: Hashable { let id: ID }

    static let height: CGFloat = 36

    /// How much of the edge is left to see with this much of the list behind it.
    static func strength(hidden: CGFloat) -> CGFloat { 1 - min(1, max(0, hidden / height)) }

    static func edge(hidden: CGFloat, from edge: UnitPoint) -> some View {
        LinearGradient(colors: [.black.opacity(strength(hidden: hidden)), .black], startPoint: edge, endPoint: edge == .top ? .bottom : .top)
            .frame(height: height)
    }
}
