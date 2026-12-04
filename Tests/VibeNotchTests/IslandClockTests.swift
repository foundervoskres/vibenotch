import Foundation
import Testing
@testable import VibeNotch

/// An event's time: five seconds at full speed, standing still while pointed at, never started over.
@Suite struct IslandClockTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 0)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    func started(_ total: TimeInterval = 5) -> IslandClock {
        var c = IslandClock(total: total)
        c.start(at: t0)
        return c
    }

    @Test func runsOutAfterItsTime() {
        let c = started()
        #expect(c.untilEnd(at: t0) == 5)
        #expect(c.left(at: at(2)) == 3)
        #expect(c.fraction(at: at(2)) == 0.6)
        #expect(c.left(at: at(7)) == 0)
    }

    @Test func pointingStopsIt() {
        var c = started()
        c.setHovered(true, at: at(2))                        // 3 s left
        #expect(c.left(at: at(60)) == 3)                     // a minute pointed at takes nothing
        #expect(c.untilEnd(at: at(60)) == .infinity)
        #expect(!c.ticking)
    }

    @Test func leavingGoesOnFromWhereItWas() {
        var c = started()
        c.setHovered(true, at: at(1))                        // 4 s left
        c.setHovered(false, at: at(4))                       // 3 s pointed at: still 4 s left
        #expect(c.left(at: at(4)) == 4)
        #expect(c.untilEnd(at: at(4)) == 4)                  // full speed again, not started over
    }

    @Test func standsStillWhileStopped() {
        var c = started()
        c.stop(at: at(2))
        #expect(c.left(at: at(10)) == 3)
        c.setHovered(true, at: at(10))                       // not on screen: no pointing
        #expect(!c.hovered)
        c.start(at: at(10))
        #expect(c.left(at: at(11)) == 2)
    }

    @Test func startingAgainIsNotHovered() {
        var c = started()
        c.setHovered(true, at: at(1))
        c.stop(at: at(1))
        c.start(at: at(2))
        #expect(!c.hovered)
        #expect(c.untilEnd(at: at(2)) == 4)
    }
}
