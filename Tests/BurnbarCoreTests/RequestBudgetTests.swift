import Foundation
import Testing
@testable import BurnbarCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func scratchURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("burnbar-budget-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("recent-requests.txt")
}

@Suite struct HourlyBudget {
    @Test func fitsUntilTheLimitThenWaitsForTheOldestToAgeOut() {
        var b = RequestBudget(limit: 3, window: 3600, url: nil, now: t0)
        for i in 0..<2 { b.record(t0.addingTimeInterval(Double(i) * 60)) }
        #expect(b.nextFree(now: t0.addingTimeInterval(120)) == nil)
        b.record(t0.addingTimeInterval(120))
        #expect(b.nextFree(now: t0.addingTimeInterval(130)) == t0.addingTimeInterval(3600))
        // Once the first request is an hour old, one more fits.
        #expect(b.nextFree(now: t0.addingTimeInterval(3600)) == nil)
    }

    @Test func aRelaunchRemembersThePreviousRunsRequests() throws {
        let url = scratchURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var first = RequestBudget(limit: 28, url: url, now: t0)
        for i in 0..<28 { first.record(t0.addingTimeInterval(Double(i) * 60)) }

        let now = t0.addingTimeInterval(30 * 60)
        var relaunched = RequestBudget(limit: 28, url: url, now: now)
        #expect(relaunched.times.count == 28)
        #expect(relaunched.nextFree(now: now) == t0.addingTimeInterval(3600))
    }

    @Test func oldAndFutureTimesOnDiskAreDropped() throws {
        let url = scratchURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lines = [t0.addingTimeInterval(-3601), t0.addingTimeInterval(-600), t0.addingTimeInterval(7200)]
            .map { String($0.timeIntervalSince1970) } + ["not a time", ""]
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)

        let b = RequestBudget(url: url, now: t0)
        #expect(b.times == [t0.addingTimeInterval(-600)])
    }

    @Test func aMissingFileIsAnEmptyBudget() {
        var b = RequestBudget(url: scratchURL(), now: t0)
        #expect(b.times.isEmpty)
        #expect(b.nextFree(now: t0) == nil)
    }
}
