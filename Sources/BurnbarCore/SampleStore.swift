import Foundation

/// Every reading Burnbar takes, kept so the burn-rate forecast, the last known values and the
/// usage timeline survive a relaunch.
///
/// On disk it is an append-only CSV (`usage-log.csv`), one line per successful fetch, so a fetch
/// every minute costs one ~90-byte write instead of rewriting the whole history. 30 days are kept;
/// older lines are dropped at launch and then once a day. In memory only the last 48 h are held,
/// enough for the forecast (longest lookback 6 h) and the menu's session chart. The timeline
/// window reads the file itself.
public final class SampleStore {
    /// The last 48 h, oldest first.
    public private(set) var samples: [Sample] = []
    private let url: URL?
    private var lastCompaction: Date?
    static let keepInMemory: TimeInterval = 48 * 3600
    static let keepOnDisk: TimeInterval = 30 * 86400
    static let header = "time,session,session_resets_at,week,week_resets_at"

    /// - Parameter legacyURL: the JSON file older versions kept (48 h). Imported once, when the log
    ///   doesn't exist yet, so history carries over on upgrade.
    public init(url: URL?, legacyURL: URL? = nil, now: Date = Date()) {
        self.url = url
        guard let url else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var lines = [Self.header]
            if let legacyURL, let data = try? Data(contentsOf: legacyURL) {
                let dec = JSONDecoder()
                dec.dateDecodingStrategy = .secondsSince1970
                let old = (try? dec.decode([Sample].self, from: data)) ?? []
                let f = Self.formatter()
                lines += old.sorted { $0.t < $1.t }.map { Self.line($0, f) }
            }
            try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        compact(now: now)
        samples = Self.read(url).filter { $0.t >= now.addingTimeInterval(-Self.keepInMemory) }
    }

    public static func defaultURL() -> URL? {
        directory()?.appendingPathComponent("usage-log.csv")
    }

    /// Where versions before the timeline kept their samples.
    public static func legacyURL() -> URL? {
        directory()?.appendingPathComponent("samples.json")
    }

    private static func directory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Burnbar", isDirectory: true)
    }

    public func append(_ u: Usage) {
        let s = Sample(u)
        samples.append(s)
        let cutoff = u.fetchedAt.addingTimeInterval(-Self.keepInMemory)
        samples.removeAll { $0.t < cutoff }
        guard let url else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data((Self.line(s) + "\n").utf8))
        }
        if let last = lastCompaction, u.fetchedAt.timeIntervalSince(last) < 86400 { return }
        compact(now: u.fetchedAt)
    }

    /// Readings from `since` on, read from disk (up to 30 days), oldest first.
    public func history(since: Date) -> [Sample] {
        guard let url else { return samples.filter { $0.t >= since } }
        return Self.read(url).filter { $0.t >= since }
    }

    /// Drops lines older than 30 days. Rewrites the file only when there is something to drop.
    private func compact(now: Date) {
        lastCompaction = now
        guard let url else { return }
        let all = Self.read(url)
        let cutoff = now.addingTimeInterval(-Self.keepOnDisk)
        guard all.contains(where: { $0.t < cutoff }) else { return }
        let kept = all.filter { $0.t >= cutoff }
        let f = Self.formatter()
        let text = ([Self.header] + kept.map { Self.line($0, f) }).joined(separator: "\n") + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: CSV

    /// `2026-11-28T17:10:00Z,39,2026-11-28T21:28:00Z,22,2026-12-05T05:00:00Z`: UTC times so the file
    /// reads the same everywhere; an unknown reset time is an empty field.
    static func line(_ s: Sample, _ f: ISO8601DateFormatter = SampleStore.formatter()) -> String {
        return [f.string(from: s.t), number(s.s), s.sReset.map(f.string) ?? "",
                number(s.w), s.wReset.map(f.string) ?? ""].joined(separator: ",")
    }

    static func parse(_ line: Substring, _ f: ISO8601DateFormatter) -> Sample? {
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        func date(_ s: Substring) -> Date? { s.isEmpty ? nil : f.date(from: String(s)) }
        guard fields.count >= 5, let t = date(fields[0]),
              let s = Double(fields[1]), let w = Double(fields[3]) else { return nil }   // skips the header
        return Sample(t: t, s: s, sReset: date(fields[2]), w: w, wReset: date(fields[4]))
    }

    static func read(_ url: URL) -> [Sample] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let f = formatter()
        return text.split(separator: "\n").compactMap { parse($0, f) }.sorted { $0.t < $1.t }
    }

    /// One formatter per call rather than a shared static: ISO8601DateFormatter isn't Sendable.
    static func formatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }

    private static func number(_ p: Double) -> String {
        p == p.rounded() ? String(Int(p)) : String(p)
    }
}
