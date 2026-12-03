import Foundation

/// The visible part of a timeline range when the chart is zoomed. Pure date arithmetic, so the
/// window's drag, pinch and scroll all share it and it can be tested without a view.
public enum ChartZoom {
    /// The narrowest zoom: 30 minutes, ten readings at the default 3-minute interval.
    public static let minSpan: TimeInterval = 30 * 60

    /// `view` moved and resized to fit `bounds`: no narrower than `minSpan` (widened about its
    /// centre), no wider than `bounds`, and shifted rather than cut where it runs past an edge.
    public static func clamp(_ view: ClosedRange<Date>, to bounds: ClosedRange<Date>) -> ClosedRange<Date> {
        let full = width(bounds)
        let w = min(full, max(minSpan, width(view)))
        let centre = view.lowerBound.addingTimeInterval(width(view) / 2)
        var lo = centre.addingTimeInterval(-w / 2)
        lo = min(max(lo, bounds.lowerBound), bounds.upperBound.addingTimeInterval(-w))
        return lo...lo.addingTimeInterval(w)
    }

    /// Zoomed by `scale` (above 1 zooms in) with `anchor` kept at the same place on screen, as a
    /// pinch does under the pointer.
    public static func scaled(_ view: ClosedRange<Date>, by scale: Double, around anchor: Date,
                              within bounds: ClosedRange<Date>) -> ClosedRange<Date> {
        guard scale > 0, scale.isFinite, width(view) > 0 else { return clamp(view, to: bounds) }
        let w = min(width(bounds), max(minSpan, width(view) / scale))
        let fraction = min(1, max(0, anchor.timeIntervalSince(view.lowerBound) / width(view)))
        let lo = anchor.addingTimeInterval(-fraction * w)
        return clamp(lo...lo.addingTimeInterval(w), to: bounds)
    }

    /// Moved by `seconds` (positive is later), stopping at the edges of `bounds`.
    public static func panned(_ view: ClosedRange<Date>, by seconds: TimeInterval,
                              within bounds: ClosedRange<Date>) -> ClosedRange<Date> {
        clamp(view.lowerBound.addingTimeInterval(seconds)...view.upperBound.addingTimeInterval(seconds), to: bounds)
    }

    /// The view shows the whole range, so the chart isn't zoomed.
    public static func coversAll(_ view: ClosedRange<Date>, of bounds: ClosedRange<Date>) -> Bool {
        width(view) >= width(bounds) - 1
    }

    static func width(_ r: ClosedRange<Date>) -> TimeInterval { r.upperBound.timeIntervalSince(r.lowerBound) }
}
