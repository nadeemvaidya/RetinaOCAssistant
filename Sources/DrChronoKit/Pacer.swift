import Foundation

/// Keeps every call the app makes to DrChrono, from all of its parts together, inside DrChrono's
/// allowance, so that DrChrono never has to refuse one. Measured on a live account the allowance is
/// about 240 calls a minute and 2,000 in any rolling hour for one API application; the app stays at
/// 150 a minute and 1,800 an hour.
///
/// Calls are let through one after another, spaced evenly. A short burst (the first twenty or so after
/// a quiet spell) goes straight through, so opening a patient or filing one PDF is not slowed down;
/// a long run of calls (a day's schedule, a batch of PDFs) is spread out instead of sent all at once.
public struct CallPacer: Sendable {
    public var perMinute: Int
    public var perHour: Int
    public var burst: Int
    /// When the next call would go if calls came evenly ("theoretical arrival time").
    private var theoretical: Double = 0
    /// When each call of the last hour was let through.
    public private(set) var recent: [Double]

    public enum Turn: Equatable {
        /// Make the call after this many seconds (0 = now).
        case go(after: Double)
        /// The hour's allowance is used up: nothing more for this many seconds.
        case wait(seconds: Int)
    }

    public init(perMinute: Int = 150, perHour: Int = 1800, burst: Int = 20, recent: [Double] = []) {
        self.perMinute = max(1, perMinute); self.perHour = max(1, perHour); self.burst = max(1, burst)
        self.recent = recent.sorted()
    }

    /// Calls let through in the hour before `now`.
    public func used(now: Double) -> Int {
        recent.reduce(0) { $0 + ($1 > now - 3600 ? 1 : 0) }
    }

    /// Takes the next turn. The turn is counted at once, so two parts of the app asking at the same
    /// moment are given different turns.
    public mutating func next(now: Double) -> Turn {
        recent.removeAll { $0 <= now - 3600 }
        if recent.count >= perHour {
            let frees = recent[recent.count - perHour] + 3600
            return .wait(seconds: max(1, Int((frees - now).rounded(.up))))
        }
        let interval = 60.0 / Double(perMinute)
        let arrival = max(theoretical, now)
        let delay = max(0, arrival - now - Double(burst - 1) * interval)
        theoretical = arrival + interval
        recent.append(now + delay)
        return .go(after: delay)
    }
}
