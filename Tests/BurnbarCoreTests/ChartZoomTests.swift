import Foundation
import Testing
@testable import BurnbarCore

@Suite struct ChartZoomMaths {
    let start = UsageParser.date("2026-11-03T00:00:00Z")!
    var bounds: ClosedRange<Date> { start...start.addingTimeInterval(30 * 86400) }
    func t(_ hours: Double) -> Date { start.addingTimeInterval(hours * 3600) }

    @Test func clampShiftsAViewBackInsideKeepingItsWidth() {
        let v = ChartZoom.clamp(t(30 * 24 - 2)...t(30 * 24 + 4), to: bounds)
        #expect(v == t(30 * 24 - 6)...t(30 * 24))
        let w = ChartZoom.clamp(t(-3)...t(1), to: bounds)
        #expect(w == t(0)...t(4))
    }

    @Test func clampWidensANarrowSelectionToTheMinimumAboutItsCentre() {
        let v = ChartZoom.clamp(t(10)...t(10).addingTimeInterval(10 * 60), to: bounds)
        #expect(ChartZoom.width(v) == ChartZoom.minSpan)
        #expect(v.lowerBound == t(10).addingTimeInterval(5 * 60 - ChartZoom.minSpan / 2))
    }

    @Test func clampNeverExceedsTheBounds() {
        #expect(ChartZoom.clamp(t(-100)...t(1000), to: bounds) == bounds)
        // A range shorter than the minimum (Today, just after midnight) is shown whole.
        let short = t(0)...t(0).addingTimeInterval(600)
        #expect(ChartZoom.clamp(short, to: short) == short)
    }

    @Test func pinchKeepsTheAnchorWhereItWas() {
        let view = t(0)...t(100)
        let v = ChartZoom.scaled(view, by: 2, around: t(25), within: bounds)
        #expect(ChartZoom.width(v) == 50 * 3600)
        // t(25) was a quarter of the way across, and still is.
        #expect(v.lowerBound == t(12.5))
    }

    @Test func pinchingOutStopsAtTheWholeRange() {
        let v = ChartZoom.scaled(t(100)...t(200), by: 0.01, around: t(150), within: bounds)
        #expect(v == bounds)
        #expect(ChartZoom.coversAll(v, of: bounds))
        #expect(!ChartZoom.coversAll(t(0)...t(100), of: bounds))
    }

    @Test func pinchingInStopsAtTheMinimum() {
        let v = ChartZoom.scaled(t(10)...t(11), by: 1000, around: t(10.5), within: bounds)
        #expect(ChartZoom.width(v) == ChartZoom.minSpan)
    }

    @Test func panningStopsAtTheEdges() {
        #expect(ChartZoom.panned(t(10)...t(20), by: 3600, within: bounds) == t(11)...t(21))
        #expect(ChartZoom.panned(t(10)...t(20), by: -100 * 3600, within: bounds) == t(0)...t(10))
    }
}
