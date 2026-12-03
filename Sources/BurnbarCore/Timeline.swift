import Foundation

/// A stretch of time during which the session % didn't change.
public struct Stretch: Sendable, Equatable {
    /// The reading that first showed this level. With one reading a minute this is the minute the
    /// change happened (to within that minute), unless `changedAfter` says the readings had a gap.
    public var start: Date
    /// When the next level was first seen, or the end of the range / last reading.
    public var end: Date
    public var percent: Double
    /// Change from the previous stretch; nil for the first stretch in the range.
    public var jump: Double?
    /// The previous reading, when it was more than `Timeline.gapLimit` before `start`: the change
    /// happened somewhere between this and `start` (Mac asleep, offline, rate-limited).
    public var changedAfter: Date?
    /// Still at this level at the latest reading.
    public var ongoing: Bool
    /// The reading before `start`: the change happened between this and `start`.
    public var previousReading: Date?

    public var duration: TimeInterval { end.timeIntervalSince(start) }
    /// The session dropped: its 5-hour window ended (or the limit was otherwise reset).
    public var isReset: Bool { (jump ?? 0) < 0 }
    public var isIdle: Bool { percent == 0 }

    public init(start: Date, end: Date, percent: Double, jump: Double?, changedAfter: Date?, ongoing: Bool,
                previousReading: Date? = nil) {
        self.start = start; self.end = end; self.percent = percent; self.jump = jump
        self.changedAfter = changedAfter; self.ongoing = ongoing; self.previousReading = previousReading
    }
}

/// Minute-level session history for a time range: flat stretches, jumps, resets and gaps.
public struct Timeline: Sendable, Equatable {
    public var from: Date
    public var to: Date
    /// Oldest first, clipped to the range.
    public var stretches: [Stretch]
    /// Weekly % at each change, oldest first, starting at `from` when known.
    public var week: [WeekPoint]
    /// Periods with no readings (Mac asleep, off or offline), clipped to the range.
    public var gaps: [Gap]
    public var summary: Summary

    public struct WeekPoint: Sendable, Equatable {
        public var t: Date
        public var percent: Double
    }

    public struct Gap: Sendable, Equatable {
        public var start: Date
        public var end: Date
        public var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    public struct Summary: Sendable, Equatable {
        /// Time with readings and the session above 0 %.
        public var active: TimeInterval
        /// Time with readings and the session at 0 %.
        public var idle: TimeInterval
        public var longestIdle: TimeInterval
        /// Distinct 5-hour windows that saw usage.
        public var sessions: Int
        /// The largest rise, and the reading that first showed it.
        public var biggestJump: (amount: Double, at: Date)?

        public static func == (a: Summary, b: Summary) -> Bool {
            a.active == b.active && a.idle == b.idle && a.longestIdle == b.longestIdle && a.sessions == b.sessions
                && a.biggestJump?.amount == b.biggestJump?.amount && a.biggestJump?.at == b.biggestJump?.at
        }
    }

    /// The current 5-hour session window, or the last 5 hours when no window is open.
    public static func sessionWindow(reset: Date?, now: Date) -> ClosedRange<Date> {
        let length = LimitKind.session.length
        if let r = reset, r > now, r.addingTimeInterval(-length) <= now { return r.addingTimeInterval(-length)...r }
        return now.addingTimeInterval(-length)...now
    }

    /// Readings further apart than this mean Burnbar wasn't reading in between. Fetches run every
    /// 60 s with up to 6 s of timer tolerance; retries after a failure are 30 s apart.
    public static let gapLimit: TimeInterval = 150

    /// - Parameters:
    ///   - samples: readings in any order; those before `from` set the starting level.
    ///   - to: the end of the range, usually now. Readings after it are ignored.
    ///   - maxSpacing: readings further apart than this are a gap; defaults to `gapLimit`.
    public static func build(_ samples: [Sample], from: Date, to: Date,
                             maxSpacing: TimeInterval = Timeline.gapLimit) -> Timeline {
        let sorted = samples.filter { $0.t <= to }.sorted { $0.t < $1.t }
        // The last reading before the range gives the level at its start.
        let firstIn = sorted.firstIndex { $0.t >= from } ?? sorted.endIndex
        let startIndex = max(0, firstIn - 1)
        let used = Array(sorted[startIndex...])
        var stretches: [Stretch] = []
        var gaps: [Gap] = []
        var week: [WeekPoint] = []

        // Before the first reading nothing is known: the log started later (a 30-day range on a new
        // install), or the Mac was off. Without this the time was left blank, which read as no use.
        if let first = used.first {
            if first.t.timeIntervalSince(from) > maxSpacing { gaps.append(Gap(start: from, end: min(first.t, to))) }
        } else if to > from {
            gaps.append(Gap(start: from, end: to))
        }

        func level(_ p: Double) -> Double { p.rounded() }

        for (i, s) in used.enumerated() {
            let t = max(s.t, from)
            let previous = i > 0 ? used[i - 1] : nil
            if let p = previous, s.t.timeIntervalSince(p.t) > maxSpacing {
                let g = Gap(start: max(p.t, from), end: s.t)
                if g.end > g.start { gaps.append(g) }
            }
            if week.last.map({ level($0.percent) != level(s.w) }) ?? true {
                week.append(WeekPoint(t: t, percent: s.w))
            }
            if let current = stretches.last, level(current.percent) == level(s.s) { continue }
            if !stretches.isEmpty { stretches[stretches.count - 1].end = t }
            var changedAfter: Date?
            if let p = previous, s.t.timeIntervalSince(p.t) > maxSpacing { changedAfter = p.t }
            stretches.append(Stretch(start: t, end: t, percent: s.s,
                                     jump: stretches.last.map { level(s.s) - level($0.percent) },
                                     changedAfter: changedAfter, ongoing: false,
                                     previousReading: previous.map { max($0.t, from) }))
        }

        // Close the last stretch: at the end of the range if readings are current, else at the last
        // reading (and the time after it is a gap).
        if let last = used.last, !stretches.isEmpty {
            let current = to.timeIntervalSince(last.t) <= maxSpacing
            stretches[stretches.count - 1].end = current ? to : max(last.t, from)
            stretches[stretches.count - 1].ongoing = current
            if !current { gaps.append(Gap(start: max(last.t, from), end: to)) }
        }
        // A level that changed exactly at `from` leaves an empty stretch in front; drop empties
        // except the last, which holds the current level.
        let lastIndex = stretches.count - 1
        stretches = stretches.enumerated().filter { $0.offset == lastIndex || $0.element.duration > 0 }.map(\.element)

        return Timeline(from: from, to: to, stretches: stretches, week: week, gaps: gaps,
                        summary: summarise(stretches, gaps: gaps, samples: used.filter { $0.t >= from }))
    }

    static func summarise(_ stretches: [Stretch], gaps: [Gap], samples: [Sample]) -> Summary {
        /// Time inside [a, b] not covered by a gap.
        func tracked(_ a: Date, _ b: Date) -> TimeInterval {
            var total = b.timeIntervalSince(a)
            for g in gaps {
                let lo = max(a, g.start), hi = min(b, g.end)
                if hi > lo { total -= hi.timeIntervalSince(lo) }
            }
            return max(0, total)
        }
        var active: TimeInterval = 0, idle: TimeInterval = 0, longestIdle: TimeInterval = 0
        var biggest: (amount: Double, at: Date)?
        for s in stretches {
            let d = tracked(s.start, s.end)
            if s.isIdle {
                idle += d
                longestIdle = max(longestIdle, d)
            } else {
                active += d
            }
            if let j = s.jump, j > 0, j > (biggest?.amount ?? 0) { biggest = (j, s.start) }
        }
        var windows: [Date] = []
        for s in samples where s.s > 0 {
            guard let r = s.sReset else { continue }
            if !windows.contains(where: { Forecast.sameWindow($0, r) }) { windows.append(r) }
        }
        return Summary(active: active, idle: idle, longestIdle: longestIdle, sessions: windows.count,
                       biggestJump: biggest)
    }
}
