import SwiftUI
import BurnbarCore

/// Minute-level session chart: the session % as a step line with a soft fill, every jump as a dot
/// at the minute it was first seen, each flat stretch labelled with its level and how long it held,
/// idle stretches (0 %) shaded, gaps in the readings hatched with the line grey and dashed across
/// them, session resets as dashed lines and
/// the weekly % as a thin dashed line. Drawn with Canvas so the window and the menu share one
/// renderer; `compact` (the menu) keeps only the line, fill, idle shading and the "now" dot.
struct TimelineChart: View {
    let timeline: Timeline
    /// The x axis. Can run past `timeline.to` (the rest of the current session window stays empty).
    let domain: ClosedRange<Date>
    var compact = false
    /// The time under the pointer (window only).
    var hovered: Binding<Date?> = .constant(nil)
    /// The whole range, and the part of it zoomed to (window only). With both set, dragging across
    /// the chart zooms to that stretch, pinching zooms about the pointer, a sideways scroll moves
    /// along, and a double-click zooms out. `domain` is what's shown.
    var bounds: ClosedRange<Date>? = nil
    var zoom: Binding<ClosedRange<Date>?>? = nil

    @Environment(\.colorScheme) private var scheme
    // Not `@State` (a macro the Command Line Tools can't build); see UsageTimelineView.
    private var _drag = State<DragSpan?>(initialValue: nil)
    private var _pinch = State<Pinch?>(initialValue: nil)
    private var _scroll = State(initialValue: ScrollMonitor())

    private struct DragSpan { var start: CGFloat; var end: CGFloat }
    private struct Pinch { var view: ClosedRange<Date>; var anchor: Date }

    private var zoomable: Bool { !compact && bounds != nil && zoom != nil }

    var body: some View {
        GeometryReader { geo in
            let _ = (_scroll.wrappedValue.handler = zoomable
                ? { [self] e in scrolled(e, size: geo.size, frame: geo.frame(in: .global)) } : nil)
            Canvas { ctx, size in draw(&ctx, size) }
                .onContinuousHover(coordinateSpace: .local) { phase in
                    guard !compact, _drag.wrappedValue == nil else { return }
                    switch phase {
                    case .active(let p):
                        let f = layout(geo.size)
                        let t = f.time(p.x)
                        hovered.wrappedValue = (p.x >= f.plot.minX && p.x <= f.plot.maxX && t <= timeline.to) ? t : nil
                    case .ended:
                        hovered.wrappedValue = nil
                    }
                }
                .gesture(dragToZoom(geo.size), including: zoomable ? .all : .subviews)
                .simultaneousGesture(pinchToZoom(geo.size), including: zoomable ? .all : .subviews)
                .simultaneousGesture(TapGesture(count: 2).onEnded { zoom?.wrappedValue = nil },
                                     including: zoomable ? .all : .subviews)
                .onAppear { if zoomable { _scroll.wrappedValue.start() } }
                .onDisappear { _scroll.wrappedValue.stop() }
        }
        .accessibilityElement()
        .accessibilityLabel(accessibilitySummary)
    }

    // MARK: Zoom

    /// Drag across the chart to zoom to that stretch; a drag inside a zoomed chart zooms further.
    private func dragToZoom(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .local)
            .onChanged { v in
                hovered.wrappedValue = nil
                _drag.wrappedValue = DragSpan(start: v.startLocation.x, end: v.location.x)
            }
            .onEnded { v in
                _drag.wrappedValue = nil
                guard let zoom, let bounds else { return }
                let f = layout(size)
                let a = f.time(v.startLocation.x), b = f.time(v.location.x)
                let picked = ChartZoom.clamp(min(a, b)...max(a, b), to: bounds)
                zoom.wrappedValue = ChartZoom.coversAll(picked, of: bounds) ? nil : picked
            }
    }

    /// Pinch to zoom about the point under the fingers; pinching all the way out ends the zoom.
    private func pinchToZoom(_ size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                guard let zoom, let bounds else { return }
                let start = _pinch.wrappedValue ?? Pinch(view: domain, anchor: layout(size).time(v.startLocation.x))
                if _pinch.wrappedValue == nil { _pinch.wrappedValue = start }
                let next = ChartZoom.scaled(start.view, by: v.magnification, around: start.anchor, within: bounds)
                zoom.wrappedValue = ChartZoom.coversAll(next, of: bounds) ? nil : next
            }
            .onEnded { _ in _pinch.wrappedValue = nil }
    }

    /// A sideways two-finger scroll (or Shift-scroll with a mouse) over a zoomed chart moves along
    /// the range. Returns true when it used the event. SwiftUI on macOS 14 has no scroll-wheel
    /// handler outside a ScrollView, hence the event monitor.
    private func scrolled(_ e: NSEvent, size: CGSize, frame: CGRect) -> Bool {
        guard let zoom, let bounds, zoom.wrappedValue != nil,
              e.window?.contentViewController is NSHostingController<UsageTimelineView>,
              let content = e.window?.contentView,
              frame.contains(content.convert(e.locationInWindow, from: nil)) else { return false }
        let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        guard dx != 0, abs(dx) > abs(dy) else { return false }
        let points = e.hasPreciseScrollingDeltas ? dx : dx * 8
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        // Content follows the fingers: moving them right brings earlier time into view.
        let seconds = -Double(points / max(1, layout(size).plot.width)) * span
        zoom.wrappedValue = ChartZoom.panned(domain, by: seconds, within: bounds)
        return true
    }

    /// Holds the scroll-wheel monitor; `handler` is replaced on every render so it sees the
    /// current range and zoom.
    @MainActor private final class ScrollMonitor {
        var handler: ((NSEvent) -> Bool)?
        private var monitor: Any?

        func start() {
            guard monitor == nil else { return }
            // Local monitors run on the main thread.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                nonisolated(unsafe) let event = e
                let used = MainActor.assumeIsolated { self?.handler?(event) ?? false }
                return used ? nil : e
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    // MARK: Geometry

    private struct Frame {
        var plot: CGRect
        var domain: ClosedRange<Date>
        func x(_ t: Date) -> CGFloat {
            let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
            guard span > 0 else { return plot.minX }
            return plot.minX + CGFloat(t.timeIntervalSince(domain.lowerBound) / span) * plot.width
        }
        func y(_ p: Double) -> CGFloat { plot.maxY - CGFloat(min(100, max(0, p)) / 100) * plot.height }
        func time(_ x: CGFloat) -> Date {
            let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
            let f = Double((x - plot.minX) / max(1, plot.width))
            return domain.lowerBound.addingTimeInterval(min(1, max(0, f)) * span)
        }
    }

    private func layout(_ size: CGSize) -> Frame {
        let plot = compact
            ? CGRect(x: 0, y: 3, width: size.width, height: size.height - 4)
            : CGRect(x: 38, y: 16, width: size.width - 38 - 10, height: size.height - 16 - 24)
        return Frame(plot: plot, domain: domain)
    }

    // MARK: Colours

    private var dark: Bool { scheme == .dark }
    private var accent: Color { Self.accent(dark: dark) }

    /// The session line's orange, tuned separately for dark and light backgrounds.
    nonisolated static func accent(dark: Bool) -> Color {
        dark ? Color(red: 1, green: 0.541, blue: 0.298) : Color(red: 0.878, green: 0.4, blue: 0.184)
    }
    private func ink(_ a: Double) -> Color { Color.primary.opacity(a) }

    // MARK: Drawing

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let f = layout(size)
        guard f.plot.width > 10, f.plot.height > 10 else { return }
        let stretches = timeline.stretches.filter { $0.end > domain.lowerBound }

        // Idle stretches (0 %), at least 10 minutes long.
        for s in stretches where s.isIdle && s.duration >= 600 {
            let r = CGRect(x: f.x(s.start), y: f.plot.minY, width: f.x(s.end) - f.x(s.start), height: f.plot.height)
            ctx.fill(Path(r), with: .color(ink(dark ? 0.05 : 0.04)))
            if !compact {
                label(&ctx, "idle \(Format.duration(s.duration))", in: r, at: CGPoint(x: r.midX, y: r.maxY - 8),
                      color: ink(0.4))
            }
        }

        // Gaps in the readings: hatched.
        for g in timeline.gaps {
            let r = CGRect(x: f.x(g.start), y: f.plot.minY, width: f.x(g.end) - f.x(g.start), height: f.plot.height)
            ctx.drawLayer { layer in
                layer.clip(to: Path(r))
                var hatch = Path()
                var x = r.minX - r.height
                while x < r.maxX {
                    hatch.move(to: CGPoint(x: x, y: r.maxY))
                    hatch.addLine(to: CGPoint(x: x + r.height, y: r.minY))
                    x += 6
                }
                layer.stroke(hatch, with: .color(ink(0.08)), lineWidth: 1)
            }
            if !compact {
                label(&ctx, "no readings", in: r, at: CGPoint(x: r.midX, y: r.minY + 22), color: ink(0.45))
            }
        }

        if !compact { drawAxes(&ctx, f) }

        // Baseline.
        ctx.fill(Path(CGRect(x: f.plot.minX, y: f.plot.maxY, width: f.plot.width, height: 1)),
                 with: .color(ink(dark ? 0.15 : 0.12)))

        // Session resets. Over a week or a month they are close together, so a label is drawn only
        // where it clears the previous one.
        var labelledUpTo = -CGFloat.infinity
        for s in stretches where s.isReset && s.start >= domain.lowerBound {
            let x = f.x(s.start)
            var line = Path()
            line.move(to: CGPoint(x: x, y: f.plot.minY))
            line.addLine(to: CGPoint(x: x, y: f.plot.maxY))
            ctx.stroke(line, with: .color(ink(0.4)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            if !compact && x > labelledUpTo {
                let text = ctx.resolve(Text("reset \(Self.time(s.start))").font(.system(size: 10)).foregroundColor(ink(0.55)))
                let end = x + 4 + text.measure(in: CGSize(width: 400, height: 40)).width
                guard end <= f.plot.maxX else { continue }
                ctx.draw(text, at: CGPoint(x: x + 4, y: f.plot.minY + 1), anchor: .topLeading)
                labelledUpTo = end + 8
            }
        }

        // Weekly %.
        if !compact, let first = timeline.week.first {
            var path = Path()
            path.move(to: CGPoint(x: f.x(max(first.t, domain.lowerBound)), y: f.y(first.percent)))
            var last = first
            for p in timeline.week.dropFirst() {
                path.addLine(to: CGPoint(x: f.x(p.t), y: f.y(last.percent)))
                path.addLine(to: CGPoint(x: f.x(p.t), y: f.y(p.percent)))
                last = p
            }
            path.addLine(to: CGPoint(x: f.x(timeline.to), y: f.y(last.percent)))
            ctx.stroke(path, with: .color(ink(dark ? 0.42 : 0.38)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
        }

        // Session % as a step line with a soft fill underneath.
        guard let first = stretches.first else { return }
        var line = Path()
        line.move(to: CGPoint(x: f.x(max(first.start, domain.lowerBound)), y: f.y(first.percent)))
        for (i, s) in stretches.enumerated() {
            if i > 0 { line.addLine(to: CGPoint(x: f.x(s.start), y: f.y(s.percent))) }
            line.addLine(to: CGPoint(x: f.x(s.end), y: f.y(s.percent)))
        }
        var area = line
        area.addLine(to: CGPoint(x: f.x(stretches[stretches.count - 1].end), y: f.plot.maxY))
        area.addLine(to: CGPoint(x: f.x(max(first.start, domain.lowerBound)), y: f.plot.maxY))
        area.closeSubpath()
        // Only time with readings is orange. Across a gap (asleep, Burnbar not running, offline,
        // rate-limited) the level isn't known, so the last known level is drawn grey and dashed.
        var gapMask = Path()
        for g in timeline.gaps {
            gapMask.addRect(CGRect(x: f.x(g.start), y: f.plot.minY - 4, width: f.x(g.end) - f.x(g.start), height: f.plot.height + 8))
        }
        let hasGaps = !timeline.gaps.isEmpty
        ctx.drawLayer { layer in
            if hasGaps { layer.clip(to: gapMask, options: .inverse) }
            layer.fill(area, with: .color(accent.opacity(dark ? 0.16 : 0.13)))
            layer.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: compact ? 1.5 : 2, lineJoin: .round))
        }
        if hasGaps {
            ctx.drawLayer { layer in
                layer.clip(to: gapMask)
                layer.fill(area, with: .color(ink(dark ? 0.07 : 0.05)))
                layer.stroke(line, with: .color(ink(0.38)),
                             style: StrokeStyle(lineWidth: compact ? 1.2 : 1.5, lineJoin: .round, dash: [3, 3]))
            }
        }

        if !compact {
            // Jump dots at the minute each rise was first seen; left out once an hour is narrower
            // than 3 pt (beyond about 9 days), where they would bury the line.
            let hours = domain.upperBound.timeIntervalSince(domain.lowerBound) / 3600
            for s in stretches where (s.jump ?? 0) > 0 && s.start >= domain.lowerBound && f.plot.width / hours >= 3 {
                let c = CGPoint(x: f.x(s.start), y: f.y(s.percent))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.6, y: c.y - 2.6, width: 5.2, height: 5.2)), with: .color(accent))
            }
            // Level and duration above each flat stretch wide enough to hold the label. None over a
            // stretch that lies wholly in a gap: nothing was read there, so nothing "held".
            for s in stretches where !s.isIdle && !timeline.gaps.contains(where: { $0.start <= max(s.start, domain.lowerBound) && s.end <= $0.end }) {
                let r = CGRect(x: f.x(max(s.start, domain.lowerBound)), y: f.plot.minY,
                               width: f.x(s.end) - f.x(max(s.start, domain.lowerBound)), height: f.plot.height)
                let text = "\(Format.percent(s.percent)) · \(Format.duration(s.duration))"
                label(&ctx, text, in: r, at: CGPoint(x: r.midX, y: f.y(s.percent) - 8), color: ink(0.6))
            }
        }

        // Now.
        if let last = stretches.last, last.ongoing {
            let c = CGPoint(x: f.x(last.end), y: f.y(last.percent))
            let r: CGFloat = compact ? 3 : 3.5
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r - 1.5, y: c.y - r - 1.5, width: 2 * r + 3, height: 2 * r + 3)),
                     with: .color(dark ? Color(white: 0.16) : .white))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(accent))
        }

        if let d = _drag.wrappedValue { drawSelection(&ctx, f, d) }
        if !compact, let t = hovered.wrappedValue { drawHover(&ctx, f, at: t) }
    }

    /// The stretch being dragged across, with its times.
    private func drawSelection(_ ctx: inout GraphicsContext, _ f: Frame, _ d: DragSpan) {
        let lo = max(f.plot.minX, min(d.start, d.end)), hi = min(f.plot.maxX, max(d.start, d.end))
        guard hi > lo else { return }
        let r = CGRect(x: lo, y: f.plot.minY, width: hi - lo, height: f.plot.height)
        ctx.fill(Path(r), with: .color(accent.opacity(0.12)))
        ctx.stroke(Path(r), with: .color(accent.opacity(0.6)), lineWidth: 1)
        label(&ctx, Self.span(f.time(lo)...f.time(hi)), in: r, at: CGPoint(x: r.midX, y: r.minY + 10), color: ink(0.75))
    }

    private func drawAxes(_ ctx: inout GraphicsContext, _ f: Frame) {
        for p in [25.0, 50, 75, 100] {
            ctx.fill(Path(CGRect(x: f.plot.minX, y: f.y(p), width: f.plot.width, height: 1)),
                     with: .color(ink(dark ? 0.07 : 0.06)))
        }
        for p in [0.0, 25, 50, 75, 100] {
            let text = ctx.resolve(Text(p == 0 ? "0" : "\(Int(p))%").font(.system(size: 10).monospacedDigit())
                .foregroundColor(ink(0.4)))
            ctx.draw(text, at: CGPoint(x: f.plot.minX - 6, y: f.y(p)), anchor: .trailing)
        }
        for tick in ticks(width: f.plot.width) {
            let x = f.x(tick.date)
            guard x >= f.plot.minX - 0.5, x <= f.plot.maxX + 0.5 else { continue }
            ctx.fill(Path(CGRect(x: x - 0.5, y: f.plot.maxY, width: 1, height: 4)), with: .color(ink(0.3)))
            let text = ctx.resolve(Text(tick.label).font(.system(size: 10).monospacedDigit()).foregroundColor(ink(0.55)))
            // Skip a label that would run off the chart's right edge.
            guard x + text.measure(in: CGSize(width: 400, height: 40)).width / 2 <= f.plot.maxX + 10 else { continue }
            ctx.draw(text, at: CGPoint(x: x, y: f.plot.maxY + 7), anchor: .top)
        }
    }

    /// Hour ticks for short spans, 6-hourly up to 2½ days, then day ticks, every 2, 3 or 7 days
    /// when daily ones wouldn't fit `width`; aligned to the local calendar.
    private func ticks(width: CGFloat) -> [(date: Date, label: String)] {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        let cal = Calendar.current
        let hours: Int = span <= 3 * 3600 ? 0 : span <= 7 * 3600 ? 1 : span <= 15 * 3600 ? 2
            : span <= 30 * 3600 ? 3 : span <= 60 * 3600 ? 6 : 24
        var out: [(date: Date, label: String)] = []
        if hours == 24 {
            // About 50 pt per label.
            let days = span / 86400
            let step = [1, 2, 3, 7].first { days / Double($0) * 50 <= width } ?? 7
            let f = Self.formatter(step == 1 ? "EEEd" : "dMMM")
            var d = cal.startOfDay(for: domain.lowerBound)
            var i = 0
            while d <= domain.upperBound {
                if d >= domain.lowerBound {
                    if i % step == 0 { out.append((d, f.string(from: d))) }
                    i += 1
                }
                guard let next = cal.date(byAdding: .day, value: 1, to: d) else { break }
                d = next
            }
            return out
        }
        let stepMinutes = hours == 0 ? 30 : hours * 60
        var comps = cal.dateComponents([.year, .month, .day, .hour], from: domain.lowerBound)
        comps.minute = 0
        var d = cal.date(from: comps) ?? domain.lowerBound
        while d <= domain.upperBound {
            let hour = cal.component(.hour, from: d), minute = cal.component(.minute, from: d)
            if d >= domain.lowerBound && (hour * 60 + minute) % stepMinutes == 0 { out.append((d, Self.time(d))) }
            guard let next = cal.date(byAdding: .minute, value: 30, to: d) else { break }
            d = next
        }
        return out
    }

    private func drawHover(_ ctx: inout GraphicsContext, _ f: Frame, at t: Date) {
        let x = f.x(t)
        var rule = Path()
        rule.move(to: CGPoint(x: x, y: f.plot.minY))
        rule.addLine(to: CGPoint(x: x, y: f.plot.maxY))
        ctx.stroke(rule, with: .color(ink(0.35)), lineWidth: 1)

        var lines: [String] = []
        let minute = Date(timeIntervalSince1970: (t.timeIntervalSince1970 / 60).rounded(.down) * 60)
        let oneDay = Calendar.current.isDate(domain.lowerBound, inSameDayAs: domain.upperBound)
        let heading = oneDay ? Self.time(minute) : Self.formatter("EEEdMMMjmm").string(from: minute)
        if let g = timeline.gaps.first(where: { $0.start <= t && t < $0.end }) {
            lines = [heading, "No readings \(Self.time(g.start))–\(Self.time(g.end))",
                     "Mac asleep, Burnbar not running,", "offline or rate-limited",
                     "Lasted \(Format.duration(g.duration))"]
        } else if let s = timeline.stretches.last(where: { $0.start <= t }) {
            let c = CGPoint(x: x, y: f.y(s.percent))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)),
                     with: .color(dark ? Color(white: 0.16) : .white))
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(accent), lineWidth: 2)
            let week = timeline.week.last(where: { $0.t <= t })?.percent
            lines.append(heading)
            lines.append("Session \(Format.percent(s.percent))" + (week.map { " · Week \(Format.percent($0))" } ?? ""))
            if let j = s.jump {
                let verb = j < 0 ? "Reset" : "Jumped +\(Int(j.rounded()))"
                // With readings 2+ minutes apart the change is only known to lie between two readings.
                let earlier = s.changedAfter ?? s.previousReading.flatMap { s.start.timeIntervalSince($0) > 90 ? $0 : nil }
                let when = earlier.map { "between \(Self.time($0)) and \(Self.time(s.start))" } ?? "at \(Self.time(s.start))"
                lines.append("\(verb) \(when)")
            } else {
                lines.append("Since before \(Self.time(s.start))")
            }
            let held = "Held \(Format.duration(s.duration))" + (s.ongoing ? " so far" : "")
            lines.append("\(held) (\(Self.time(s.start))–\(s.ongoing ? "now" : Self.time(s.end)))")
        }
        guard !lines.isEmpty else { return }

        let resolved = lines.enumerated().map { i, l in
            ctx.resolve(Text(l).font(.system(size: 11, weight: i == 0 ? .semibold : .regular).monospacedDigit())
                .foregroundColor(i == 0 ? ink(0.9) : ink(0.62)))
        }
        let width = (resolved.map { $0.measure(in: CGSize(width: 600, height: 40)).width }.max() ?? 100) + 20
        let height = CGFloat(lines.count) * 15 + 12
        var box = CGRect(x: x + 10, y: f.plot.minY + 6, width: width, height: height)
        if box.maxX > f.plot.maxX { box.origin.x = x - 10 - width }
        let shape = Path(roundedRect: box, cornerRadius: 8, style: .continuous)
        ctx.fill(shape, with: .color(dark ? Color(white: 0.17) : .white))
        ctx.stroke(shape, with: .color(ink(0.12)), lineWidth: 1)
        for (i, r) in resolved.enumerated() {
            ctx.draw(r, at: CGPoint(x: box.minX + 10, y: box.minY + 7 + CGFloat(i) * 15), anchor: .topLeading)
        }
    }

    /// Draws `text` centred at `point` only if it fits inside `rect` with some padding.
    private func label(_ ctx: inout GraphicsContext, _ text: String, in rect: CGRect, at point: CGPoint, color: Color) {
        let r = ctx.resolve(Text(text).font(.system(size: 10).monospacedDigit()).foregroundColor(color))
        guard r.measure(in: CGSize(width: 1000, height: 40)).width + 10 <= rect.width else { return }
        ctx.draw(r, at: point, anchor: .center)
    }

    private var accessibilitySummary: String {
        let s = timeline.summary
        var parts = ["Session usage timeline"]
        if let last = timeline.stretches.last {
            parts.append("now \(Format.percent(last.percent)), flat for \(Format.duration(last.duration))")
        }
        parts.append("\(timeline.stretches.filter { ($0.jump ?? 0) > 0 }.count) jumps")
        parts.append("idle \(Format.duration(s.idle))")
        return parts.joined(separator: ", ")
    }

    // MARK: Formatting

    nonisolated static func time(_ d: Date) -> String { formatter("jmm").string(from: d) }

    /// "Tue 2 Dec, 12:00 – 18:00", or "Tue 2 Dec, 12:00 – Wed 3 Dec, 18:00".
    nonisolated static func span(_ r: ClosedRange<Date>) -> String {
        let day = formatter("EEEdMMMjmm")
        let end = Calendar.current.isDate(r.lowerBound, inSameDayAs: r.upperBound) ? time(r.upperBound) : day.string(from: r.upperBound)
        return "\(day.string(from: r.lowerBound)) – \(end)"
    }

    /// Cached per template, locale and time zone: creating a DateFormatter costs about 0.1 ms, and
    /// the table formats every stretch on each redraw (hover, pinch), which over 30 days was ~110 ms.
    nonisolated static func formatter(_ template: String) -> DateFormatter {
        let key = "\(template)|\(Locale.current.identifier)|\(TimeZone.current.identifier)"
        formattersLock.lock()
        defer { formattersLock.unlock() }
        if let f = formatters[key] { return f }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(template)
        formatters[key] = f
        return f
    }

    // DateFormatter is safe to use from any thread once configured; the lock guards the dictionary.
    private static let formattersLock = NSLock()
    nonisolated(unsafe) private static var formatters: [String: DateFormatter] = [:]
}
