import Foundation
import Testing
@testable import BurnbarCore

private func at(_ s: String) -> Date { UsageParser.date(s)! }

/// One reading a minute from `start` for `minutes` minutes, with session % from `level(minute)`.
private func minutes(from start: String, _ count: Int, sReset: String? = "2026-11-28T19:00:00Z",
                     w: Double = 20, level: (Int) -> Double) -> [Sample] {
    (0..<count).map { i in
        Sample(t: at(start).addingTimeInterval(Double(i) * 60), s: level(i),
               sReset: sReset.map(at), w: w, wReset: at("2026-12-05T05:00:00Z"))
    }
}

@Suite struct TimelineBuilding {
    @Test func stretchesStartAtTheMinuteTheLevelChanged() {
        // 0 % for 10 min, jumps to 39 % at minute 10, to 50 % at minute 15, flat to minute 59.
        let samples = minutes(from: "2026-11-28T14:00:00Z", 60) { $0 < 10 ? 0 : $0 < 15 ? 39 : 50 }
        let tl = Timeline.build(samples, from: at("2026-11-28T14:00:00Z"), to: at("2026-11-28T14:59:30Z"))
        #expect(tl.stretches.map(\.percent) == [0, 39, 50])
        #expect(tl.stretches.map(\.start) == [at("2026-11-28T14:00:00Z"), at("2026-11-28T14:10:00Z"), at("2026-11-28T14:15:00Z")])
        #expect(tl.stretches.map(\.jump) == [nil, 39, 11])
        #expect(tl.stretches[1].duration == 5 * 60)
        #expect(tl.stretches.last?.ongoing == true)
        #expect(tl.stretches.last?.end == at("2026-11-28T14:59:30Z"))
        #expect(tl.gaps.isEmpty)
        #expect(tl.summary.idle == 10 * 60)
        #expect(tl.summary.biggestJump?.amount == 39)
        #expect(tl.summary.sessions == 1)
    }

    @Test func resetIsANegativeJump() {
        let samples = minutes(from: "2026-11-28T14:00:00Z", 20) { $0 < 12 ? 88 : 0 }
        let tl = Timeline.build(samples, from: at("2026-11-28T14:00:00Z"), to: at("2026-11-28T14:19:00Z"))
        #expect(tl.stretches.count == 2)
        #expect(tl.stretches[1].isReset && tl.stretches[1].isIdle)
        #expect(tl.stretches[1].jump == -88)
    }

    @Test func gapsAreFoundAndChangesAcrossThemFlagged() {
        var samples = minutes(from: "2026-11-28T01:00:00Z", 5) { _ in 10 }
        samples += minutes(from: "2026-11-28T07:00:00Z", 5) { _ in 30 }   // asleep 01:04 → 07:00
        let tl = Timeline.build(samples, from: at("2026-11-28T00:00:00Z"), to: at("2026-11-28T07:04:00Z"))
        // 00:00 → 01:00 is before the first reading, so it's a gap too.
        #expect(tl.gaps.map(\.start) == [at("2026-11-28T00:00:00Z"), at("2026-11-28T01:04:00Z")])
        #expect(tl.gaps.map(\.end) == [at("2026-11-28T01:00:00Z"), at("2026-11-28T07:00:00Z")])
        #expect(tl.stretches[1].changedAfter == at("2026-11-28T01:04:00Z"))
        // Gap time is neither active nor idle.
        #expect(tl.summary.active == 4 * 60 + 4 * 60)
    }

    @Test func timeBeforeTheFirstReadingIsAGap() {
        // A 30-day range when the log only started 2 days ago.
        let samples = minutes(from: "2026-11-28T10:00:00Z", 5) { _ in 10 }
        let tl = Timeline.build(samples, from: at("2026-11-01T10:00:00Z"), to: at("2026-11-28T10:04:00Z"))
        #expect(tl.gaps.first == Timeline.Gap(start: at("2026-11-01T10:00:00Z"), end: at("2026-11-28T10:00:00Z")))
        #expect(tl.gaps.count == 1)
        #expect(tl.summary.active == 4 * 60)
        // A first reading within the gap limit of the start is not a gap.
        let close = Timeline.build(samples, from: at("2026-11-28T09:59:00Z"), to: at("2026-11-28T10:04:00Z"))
        #expect(close.gaps.isEmpty)
    }

    @Test func noReadingsAtAllIsOneGap() {
        let tl = Timeline.build([], from: at("2026-11-28T00:00:00Z"), to: at("2026-11-28T06:00:00Z"))
        #expect(tl.gaps == [Timeline.Gap(start: at("2026-11-28T00:00:00Z"), end: at("2026-11-28T06:00:00Z"))])
        #expect(tl.stretches.isEmpty)
    }

    @Test func levelAtTheStartComesFromTheReadingBefore() {
        let samples = minutes(from: "2026-11-28T13:58:00Z", 10) { $0 < 5 ? 22 : 30 }
        let tl = Timeline.build(samples, from: at("2026-11-28T14:00:00Z"), to: at("2026-11-28T14:07:00Z"))
        #expect(tl.stretches.first?.start == at("2026-11-28T14:00:00Z"))
        #expect(tl.stretches.map(\.percent) == [22, 30])
        #expect(tl.stretches.first?.jump == nil)
    }

    @Test func staleReadingsEndTheLastStretchAndLeaveAGap() {
        let samples = minutes(from: "2026-11-28T14:00:00Z", 5) { _ in 12 }
        let tl = Timeline.build(samples, from: at("2026-11-28T14:00:00Z"), to: at("2026-11-28T15:00:00Z"))
        #expect(tl.stretches.last?.ongoing == false)
        #expect(tl.stretches.last?.end == at("2026-11-28T14:04:00Z"))
        #expect(tl.gaps.last?.end == at("2026-11-28T15:00:00Z"))
    }

    @Test func readingsTwoMinutesApartAreNotGaps() {
        let samples = (0..<10).map { i in
            Sample(t: at("2026-11-28T14:00:00Z").addingTimeInterval(Double(i) * 120), s: i < 5 ? 10 : 20,
                   sReset: nil, w: 0, wReset: nil)
        }
        let tl = Timeline.build(samples, from: at("2026-11-28T14:00:00Z"), to: at("2026-11-28T14:19:00Z"),
                                maxSpacing: 240)
        #expect(tl.gaps.isEmpty)
        #expect(tl.stretches[1].previousReading == at("2026-11-28T14:08:00Z"))
        #expect(tl.stretches[1].changedAfter == nil)
        #expect(tl.stretches.last?.ongoing == true)
    }

    @Test func weekPointsOnlyAtChanges() {
        let samples = (0..<10).map { i in
            Sample(t: at("2026-11-28T14:00:00Z").addingTimeInterval(Double(i) * 60), s: 5,
                   sReset: nil, w: i < 6 ? 20 : 21, wReset: nil)
        }
        let tl = Timeline.build(samples, from: at("2026-11-28T14:00:00Z"), to: at("2026-11-28T14:09:00Z"))
        #expect(tl.week.map(\.percent) == [20, 21])
    }

    @Test func sessionsCountDistinctWindowsWithUsage() {
        var samples = minutes(from: "2026-11-28T09:00:00Z", 5, sReset: "2026-11-28T14:00:00Z") { _ in 10 }
        samples += minutes(from: "2026-11-28T15:00:00Z", 5, sReset: "2026-11-28T20:00:00Z") { _ in 5 }
        samples += minutes(from: "2026-11-28T21:00:00Z", 5, sReset: nil) { _ in 0 }
        let tl = Timeline.build(samples, from: at("2026-11-28T00:00:00Z"), to: at("2026-11-28T21:04:00Z"))
        #expect(tl.summary.sessions == 2)
    }
}

@Suite struct UsageLog {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("burnbar-\(UUID().uuidString)/usage-log.csv")
    }

    private func usage(_ t: Date, s: Double, w: Double) -> Usage {
        Usage(session: LimitWindow(percent: s, resetsAt: at("2026-11-28T19:00:00Z")),
              week: LimitWindow(percent: w, resetsAt: nil), fetchedAt: t)
    }

    @Test func appendsAndReadsBack() {
        let url = tempURL()
        let now = at("2026-11-28T14:00:00Z")
        let store = SampleStore(url: url, now: now)
        store.append(usage(now, s: 39, w: 22))
        store.append(usage(now.addingTimeInterval(60), s: 39.5, w: 22))
        let again = SampleStore(url: url, now: now.addingTimeInterval(120))
        #expect(again.samples.count == 2)
        #expect(again.samples[1].s == 39.5)
        #expect(again.samples[0].sReset == at("2026-11-28T19:00:00Z"))
        #expect(again.samples[0].wReset == nil)
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        #expect(text.hasPrefix("time,session,"))
        #expect(text.contains("2026-11-28T14:00:00Z,39,2026-11-28T19:00:00Z,22,\n"))
    }

    @Test func importsTheLegacyJSONOnce() throws {
        let url = tempURL()
        let legacy = url.deletingLastPathComponent().appendingPathComponent("samples.json")
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        let old = [Sample(t: at("2026-11-28T10:00:00Z"), s: 5, sReset: nil, w: 1, wReset: nil)]
        try enc.encode(old).write(to: legacy)
        let store = SampleStore(url: url, legacyURL: legacy, now: at("2026-11-28T12:00:00Z"))
        #expect(store.samples == old)
        let again = SampleStore(url: url, legacyURL: legacy, now: at("2026-11-28T12:00:00Z"))
        #expect(again.samples.count == 1)
    }

    @Test func keepsThirtyDaysOnDiskAnd48HoursInMemory() {
        let url = tempURL()
        let now = at("2026-11-28T14:00:00Z")
        let store = SampleStore(url: url, now: now.addingTimeInterval(-40 * 86400))
        for days in [35.0, 10, 1, 0] {
            store.append(usage(now.addingTimeInterval(-days * 86400), s: days, w: 0))
        }
        let again = SampleStore(url: url, now: now)
        #expect(again.samples.map(\.s) == [1, 0])
        #expect(again.history(since: now.addingTimeInterval(-60 * 86400)).map(\.s) == [10, 1, 0])
    }
}
