import AppKit
import SwiftUI
import Testing
@testable import VibeNotch

/// A list fades out at an edge with more behind it: what is scrolled to stays clear of that.
@MainActor
@Suite struct ScrollFadeTests {
    @Observable final class Target { var id: Int? }

    struct Rows: View {
        let target: Target
        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(0..<20) { i in Color.gray.frame(height: 50).clearOfTheFade(i) }
                    }
                    .fadesWhereItScrolls()
                }
                .onChange(of: target.id) { _, id in if let id { proxy.scrollTo(ScrollFade.Row(id: id)) } }
            }
            .frame(width: 200, height: 300)
        }
    }

    @Test func aRowScrolledToIsClearOfTheFade() async throws {
        let target = Target()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.alphaValue = 0
        w.contentView = NSHostingView(rootView: Rows(target: target))
        w.orderFrontRegardless()
        defer { w.close() }
        func scroll(_ v: NSView?) -> NSScrollView? { (v as? NSScrollView) ?? v?.subviews.lazy.compactMap { scroll($0) }.first }
        func shown(_ id: Int) async throws -> CGRect {
            target.id = id
            try await Task.sleep(for: .milliseconds(200))
            return try #require(scroll(w.contentView)).contentView.bounds
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await shown(2).minY == 0)                              // in sight: nothing moves
        #expect(try await shown(7).maxY >= 8 * 50 + ScrollFade.height)     // below: with room under it
        #expect(try await shown(1).minY <= 1 * 50 - ScrollFade.height)     // above: with room over it
        #expect(try await shown(19).maxY == 20 * 50)                       // the last: at the end, where nothing fades
        #expect(ScrollFade.strength(hidden: 0) == 1 && ScrollFade.strength(hidden: -20) == 1 && ScrollFade.strength(hidden: 100) == 0)
    }
}
