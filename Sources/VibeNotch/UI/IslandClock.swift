import Foundation

/// How long an event has left. It runs at full speed, stands still while pointed at (pointing never
/// resets it) and while the event is not on screen (on its way between the closed notch and the open
/// panel). Time is given, so it is checked without waiting.
struct IslandClock: Equatable {
    static let hoverRate = 0.0

    let total: TimeInterval
    /// Event time left at `since`.
    private(set) var left: TimeInterval
    /// When it was last started or changed speed; nil while stopped.
    private(set) var since: Date?
    private(set) var hovered = false

    init(total: TimeInterval) {
        self.total = total
        left = total
    }

    var running: Bool { since != nil }
    /// Never on screen yet (one carried between the notch and the panel has been).
    var fresh: Bool { since == nil && left == total }
    private var rate: Double { hovered ? Self.hoverRate : 1 }

    func left(at now: Date) -> TimeInterval {
        guard let since else { return left }
        return max(0, left - now.timeIntervalSince(since) * rate)
    }

    /// Real seconds until it runs out, at the speed it runs now (never, while it stands still).
    func untilEnd(at now: Date) -> TimeInterval { rate > 0 ? left(at: now) / rate : .infinity }
    /// Its time goes down now: on screen and not pointed at.
    var ticking: Bool { running && rate > 0 }

    /// The part left, 1 to 0.
    func fraction(at now: Date) -> Double { total > 0 ? left(at: now) / total : 0 }

    /// The event is on screen; a pointer resting where it appears counts only once it moves.
    mutating func start(at now: Date) {
        left = left(at: now)
        since = now
        hovered = false
    }

    mutating func stop(at now: Date) {
        left = left(at: now)
        since = nil
        hovered = false
    }

    mutating func setHovered(_ h: Bool, at now: Date) {
        guard h != hovered, running else { return }
        left = left(at: now)
        since = now
        hovered = h
    }
}
