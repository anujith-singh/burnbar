import SwiftUI
import BurnbarCore

/// Whether the timeline adds its own readings, and how often. Shared by the menu and the window
/// through UserDefaults, so either can change it.
enum TimelineSettings {
    static let enabledKey = "timeline.enabled"
    static let intervalKey = "timeline.interval"
    /// Seconds between readings. The usage endpoint allows about 30 requests an hour (DECISIONS §13):
    /// 3 minutes is 20, leaving room for Refresh Now, wake and reset fetches. Anything slower than 5
    /// adds nothing on power, where the menu bar already reads every 5 minutes.
    static let intervals = [180, 300]

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var interval: Int {
        get {
            let v = UserDefaults.standard.integer(forKey: intervalKey)
            return intervals.contains(v) ? v : 180
        }
        set { UserDefaults.standard.set(newValue, forKey: intervalKey) }
    }

    /// Readings further apart than this count as a gap (asleep, offline): the interval plus room for
    /// timer tolerance and the hourly budget's occasional delay.
    static var gapLimit: TimeInterval { TimeInterval(interval) * 1.5 + 60 }

    /// Every minute (60 s), then every 2 minutes (120 s), were earlier choices; the endpoint can't
    /// sustain either.
    static func migrate() {
        if [60, 120].contains(UserDefaults.standard.integer(forKey: intervalKey)) { interval = 180 }
    }
}

enum TimelineRange: String, CaseIterable, Identifiable {
    /// 30 days covers a billing month, and is all the log keeps (SampleStore).
    case session = "Session", today = "Today", day = "24 h", week = "7 days", month = "30 days"
    var id: Self { self }
}

/// Feeds the timeline window: the readings from disk, plus each new one as it arrives.
@MainActor
final class TimelineModel: ObservableObject {
    @Published private(set) var samples: [Sample] = []
    @Published private(set) var now = Date()
    private let store: SampleStore
    private var loaded = false

    init(store: SampleStore) { self.store = store }

    /// Reads the last 31 days from the log (the longest range is 30 days, plus the reading before it,
    /// where the log still has one).
    func reload() {
        now = Date()
        samples = store.history(since: now.addingTimeInterval(-31 * 86400))
        loaded = true
    }

    func append(_ s: Sample) {
        guard loaded else { return }
        samples.append(s)
        now = max(now, s.t)
    }

    /// Once a minute, so "so far" durations and the stale check move even without a new reading.
    func tick() {
        guard loaded else { return }
        now = Date()
    }

    func domain(_ range: TimelineRange) -> ClosedRange<Date> {
        switch range {
        case .session: Timeline.sessionWindow(reset: samples.last?.sReset, now: now)
        case .today: Calendar.current.startOfDay(for: now)...now
        case .day: now.addingTimeInterval(-86400)...now
        case .week: now.addingTimeInterval(-7 * 86400)...now
        case .month: now.addingTimeInterval(-30 * 86400)...now
        }
    }
}

struct UsageTimelineView: View {
    @ObservedObject var model: TimelineModel
    // Not `@State`: in the macOS 27 SDK that attribute is a macro whose plugin ships only with Xcode,
    // so the Command Line Tools can't build it. This is the storage `@State` would synthesise.
    private var _range = State(initialValue: TimelineRange.today)
    private var _hovered = State<Date?>(initialValue: nil)
    /// The part of the range the chart is zoomed to; nil shows the whole range.
    private var _zoom = State<ClosedRange<Date>?>(initialValue: nil)
    @AppStorage(TimelineSettings.enabledKey) private var recording = true
    @AppStorage(TimelineSettings.intervalKey) private var interval = 180
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let bounds = model.domain(_range.wrappedValue)
        // Stats and the table follow the zoom, so they describe what the chart shows.
        let domain = _zoom.wrappedValue.map { ChartZoom.clamp($0, to: bounds) } ?? bounds
        let timeline = Timeline.build(model.samples, from: domain.lowerBound, to: min(domain.upperBound, model.now),
                                      maxSpacing: TimelineSettings.gapLimit)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Range", selection: _range.projectedValue) {
                    ForEach(TimelineRange.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                legend
            }

            // "Session now" is always now, even when zoomed into the past.
            stats(timeline, current: _zoom.wrappedValue == nil ? timeline.stretches.last
                  : Timeline.build(model.samples, from: bounds.lowerBound, to: min(bounds.upperBound, model.now),
                                   maxSpacing: TimelineSettings.gapLimit).stretches.last)

            VStack(alignment: .leading, spacing: 6) {
                zoomBar(domain)
                TimelineChart(timeline: timeline, domain: domain, hovered: _hovered.projectedValue,
                              bounds: bounds, zoom: _zoom.projectedValue)
                    .frame(height: 250)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            }
            .onChange(of: _range.wrappedValue) { _zoom.wrappedValue = nil }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Stretches").font(.system(size: 12, weight: .semibold))
                Text("every change, newest first · times are when each level was first seen (read every \(interval / 60) min)")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }

            Table(rows(timeline)) {
                TableColumn("From") { r in Text(r.from).monospacedDigit() }
                TableColumn("To") { r in Text(r.to).monospacedDigit() }
                TableColumn("Jump") { r in
                    Text(r.jump).monospacedDigit().foregroundStyle(r.isReset ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                TableColumn("Session") { r in
                    Text(r.level).monospacedDigit().foregroundStyle(r.isIdle ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                TableColumn("Held for") { r in
                    Text(r.held).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .frame(minHeight: 180)
        }
        .padding(20)
        .safeAreaInset(edge: .bottom, spacing: 0) { readingsBar }
        .frame(minWidth: 720, minHeight: 680)
    }

    /// How often the timeline reads usage. The note makes clear the menu bar's own schedule is separate.
    private var readingsBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Toggle("Record timeline", isOn: $recording)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Picker("Read usage", selection: $interval) {
                    Text("Every 3 minutes").tag(180)
                    Text("Every 5 minutes").tag(300)
                }
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(!recording)
                Spacer()
                Label("Menu bar: every 5 min on power, 15 min on battery", systemImage: "menubar.rectangle")
                    .foregroundStyle(.secondary)
                    .help("The menu bar keeps its own refresh schedule. Timeline readings are extra checks in between, and each one also updates the menu bar. Anthropic allows about 30 checks an hour, so readings are at most every 3 minutes.")
            }
            .font(.system(size: 11))
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .background(.bar)
    }

    // MARK: Pieces

    /// How to zoom, or what the zoom shows and how to leave it.
    private func zoomBar(_ domain: ClosedRange<Date>) -> some View {
        HStack(spacing: 8) {
            if _zoom.wrappedValue != nil {
                Text("Showing \(TimelineChart.span(domain))").foregroundStyle(.primary).monospacedDigit()
                Text("· scroll sideways to move · double-click to zoom out")
                Spacer()
                Button("Zoom Out") { _zoom.wrappedValue = nil }
                    .controlSize(.small)
            } else {
                Text("Drag across the chart, or pinch, to zoom in")
                Spacer()
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .frame(height: 18)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Capsule().fill(TimelineChart.accent(dark: scheme == .dark)).frame(width: 14, height: 3)
                Text("Session")
            }
            HStack(spacing: 6) {
                Path { p in p.move(to: CGPoint(x: 0, y: 1.5)); p.addLine(to: CGPoint(x: 14, y: 1.5)) }
                    .stroke(Color.primary.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .frame(width: 14, height: 3)
                Text("Week")
            }
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.06))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.primary.opacity(0.15)))
                    .frame(width: 14, height: 10)
                Text("Idle (0%)")
            }
            HStack(spacing: 6) {
                Path { p in p.move(to: CGPoint(x: 0, y: 1.5)); p.addLine(to: CGPoint(x: 14, y: 1.5)) }
                    .stroke(Color.primary.opacity(0.38), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    .frame(width: 14, height: 3)
                Text("No readings")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    private func stats(_ t: Timeline, current last: Stretch?) -> some View {
        let s = t.summary
        let jump = s.biggestJump
        return HStack(alignment: .top, spacing: 12) {
            stat("Session now", last.map { Format.percent($0.percent) } ?? "–",
                 last.map { $0.ongoing ? "flat for \(Format.duration($0.duration))" : "last read \(when($0.end))" } ?? "no readings yet")
            stat("Active", Format.duration(s.active), s.sessions == 1 ? "1 session" : "\(s.sessions) sessions")
            stat("Idle (0%)", Format.duration(s.idle), s.longestIdle > 0 ? "longest \(Format.duration(s.longestIdle))" : " ")
            stat("Biggest jump", jump.map { "+\(Int($0.amount.rounded()))" } ?? "–",
                 jump.map { "at \(when($0.at))" } ?? " ")
        }
    }

    private func stat(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 20, weight: .semibold)).monospacedDigit()
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Rows

    struct Row: Identifiable {
        var id: Date
        var from: String
        var to: String
        var jump: String
        var level: String
        var held: String
        var isReset: Bool
        var isIdle: Bool
    }

    /// "6:55 PM" today, otherwise "Sat 6:55 PM".
    private func when(_ d: Date) -> String {
        Calendar.current.isDate(d, inSameDayAs: model.now) ? TimelineChart.time(d)
            : TimelineChart.formatter("EEEjmm").string(from: d)
    }

    private func rows(_ t: Timeline) -> [Row] {
        return t.stretches.reversed().map { s in
            var jump = "–"
            if let j = s.jump { jump = j < 0 ? "reset ↺" : "+\(Int(j.rounded()))" }
            var from = when(s.start)
            if let after = s.changedAfter { from = "\(when(after))–\(TimelineChart.time(s.start))" }
            return Row(id: s.start, from: from, to: s.ongoing ? "now" : when(s.end), jump: jump,
                       level: s.isIdle ? "idle" : Format.percent(s.percent),
                       held: Format.duration(s.duration) + (s.ongoing ? " so far" : ""),
                       isReset: s.isReset, isIdle: s.isIdle)
        }
    }
}
