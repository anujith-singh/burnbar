import Foundation

/// Burnbar's side of the usage endpoint's rate limit: when each recent request started, so
/// scheduling stays under the limit (DECISIONS §13).
///
/// Kept on disk (`recent-requests.txt`, one Unix time per line, at most `limit` lines) because the
/// server counts across relaunches: a copy that starts fresh after an install, a login or a crash
/// would otherwise spend an allowance the previous run already used, and get 429s.
public struct RequestBudget: Sendable {
    /// Requests allowed in any `window`.
    public let limit: Int
    public let window: TimeInterval
    /// Oldest first; only those within `window` of the last check.
    public private(set) var times: [Date]
    private let url: URL?

    public init(limit: Int = 28, window: TimeInterval = 3600, url: URL?, now: Date = Date()) {
        self.limit = limit
        self.window = window
        self.url = url
        let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        times = text.split(whereSeparator: \.isNewline)
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)).map(Date.init(timeIntervalSince1970:)) }
            .sorted()
        prune(now: now)
    }

    public static func defaultURL() -> URL? {
        SampleStore.directory()?.appendingPathComponent("recent-requests.txt")
    }

    /// Counts a request that starts at `t`, and saves.
    public mutating func record(_ t: Date) {
        times.append(t)
        prune(now: t)
        save()
    }

    /// When the next request fits in the budget; nil if it fits now.
    public mutating func nextFree(now: Date) -> Date? {
        prune(now: now)
        guard times.count >= limit else { return nil }
        return times[times.count - limit].addingTimeInterval(window)
    }

    /// Drops requests older than the window. Times more than a minute in the future (the clock was
    /// set back) are dropped too, or they would hold the budget for longer than the window.
    private mutating func prune(now: Date) {
        let window = window
        times.removeAll { now.timeIntervalSince($0) >= window || $0.timeIntervalSince(now) > 60 }
        if times.count > limit { times.removeFirst(times.count - limit) }
    }

    private func save() {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = times.map { String(format: "%.3f", $0.timeIntervalSince1970) }.joined(separator: "\n") + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
