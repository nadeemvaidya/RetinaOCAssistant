import Foundation

/// Keeps every call the app makes to DrChrono, from all of its parts together, inside DrChrono's
/// allowance, so that DrChrono never has to refuse one.
///
/// DrChrono gives each API application **500 calls an hour, counted from the top of each hour**, unless
/// it has agreed to more (https://support.drchrono.com/home/how-to-handle-api-errors). The app allows
/// itself nine tenths of the limit. Work nobody is waiting for (the schedule refreshing itself, the
/// Square check, a held batch of PDFs) stops at about half, so what is left is there for the things a
/// person does: opening a day, a letter, a form, filing a PDF.
///
/// Calls are also spaced, in case DrChrono minds how fast they come as well as how many: the first ten
/// after a quiet spell go straight through, and a longer run goes at a hundred a minute.
public struct CallPacer: Sendable {
    /// DrChrono's limit for the API application, in calls per clock hour.
    public var limit: Int
    public var perMinute: Int
    public var burst: Int
    private var theoretical: Double = 0
    /// When each recent call was let through.
    public private(set) var recent: [Double]

    public enum Turn: Equatable {
        /// Make the call after this many seconds (0 = now).
        case go(after: Double)
        /// The hour's allowance is used up: nothing more for this many seconds (until the hour turns).
        case wait(seconds: Int)
    }

    public init(limit: Int = 500, perMinute: Int = 100, burst: Int = 10, recent: [Double] = []) {
        self.limit = max(20, limit); self.perMinute = max(1, perMinute); self.burst = max(1, burst)
        self.recent = recent.sorted()
    }

    /// What the app lets itself use in an hour: nine tenths of the limit.
    public var allowed: Int { limit * 9 / 10 }
    /// Where unattended work stops, leaving the rest for what a person does.
    public var unattended: Int { limit / 2 }

    private static func hourStart(_ now: Double) -> Double { (now / 3600).rounded(.down) * 3600 }

    /// Calls let through since the top of the hour.
    public func used(now: Double) -> Int {
        let start = Self.hourStart(now)
        return recent.reduce(0) { $0 + ($1 >= start ? 1 : 0) }
    }

    /// Seconds until the hour turns and the count starts again (a few seconds over, for clocks that differ).
    public func untilReset(now: Double) -> Int {
        Int((Self.hourStart(now) + 3600 - now).rounded(.up)) + 5
    }

    /// Whether unattended work may start now.
    public func roomForUnattended(now: Double) -> Bool { used(now: now) < unattended }

    /// Takes the next turn. The turn is counted at once, so two parts of the app asking at the same
    /// moment are given different turns.
    public mutating func next(now: Double) -> Turn {
        let start = Self.hourStart(now)
        recent.removeAll { $0 < start }
        if recent.count >= allowed { return .wait(seconds: untilReset(now: now)) }
        let interval = 60.0 / Double(perMinute)
        let arrival = max(theoretical, now)
        var delay = max(0, arrival - now - Double(burst - 1) * interval)
        if delay < 0.001 { delay = 0 }
        theoretical = arrival + interval
        recent.append(now + delay)
        return .go(after: delay)
    }
}
