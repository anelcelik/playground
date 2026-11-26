// Home Screen widgets: the streak with this week, and the next plan.
//
// The app (lib/services/widget_service.dart → WidgetBridge in AppDelegate)
// writes everything as JSON into the App Group, already in the app's
// language and colours. The widgets only pick "today" out of it, so they
// stay right after midnight without the app being opened.

import SwiftUI
import WidgetKit

private let appGroup = "group.com.playground.tracker"
private let dataKey = "widget_data"

// MARK: - Data from the app

struct WidgetData: Decodable {
    struct StreakDay: Decodable {
        let days: Int
        let label: String
        let status: String
        let atRisk: Bool
    }

    struct Plan: Decodable {
        let date: String
        let day: String
        let title: String
        let detail: String
    }

    struct Texts: Decodable {
        let today: String
        let tomorrow: String
        let nextPlan: String
        let noPlans: String
    }

    struct Palette: Decodable {
        let bg: String
        let txt: String
        let txt2: String
        let accent: String
        let accentTxt: String
        let accentLt: String
        let hairline: String
        let dark: Bool
    }

    /// -1 vacation, 0 nobody went out, 1 one parent, 2+ both.
    let days: [String: Int]
    let streaks: [String: StreakDay]
    let plans: [Plan]
    /// Monday first, one letter each.
    let weekdays: [String]
    let texts: Texts
    let colors: Palette

    static func load() -> WidgetData? {
        guard let json = UserDefaults(suiteName: appGroup)?.string(forKey: dataKey),
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(WidgetData.self, from: data)
    }

    /// Shown in the widget gallery before the app has written anything.
    static let sample = WidgetData(
        days: {
            var d: [String: Int] = [:]
            let today = Calendar.current.startOfDay(for: Date())
            for (i, mark) in [2, 1, 0, 2, 2, 1, 2].enumerated() {
                d[dayKey(Calendar.current.date(byAdding: .day, value: i - 6, to: today)!)] = mark
            }
            return d
        }(),
        streaks: [dayKey(Date()): StreakDay(days: 12, label: "DAY STREAK",
                                            status: "Done for today", atRisk: false)],
        plans: [Plan(date: dayKey(Date()), day: "", title: "Football", detail: "Evening · Bean"),
                Plan(date: dayKey(Calendar.current.date(byAdding: .day, value: 1, to: Date())!),
                     day: "", title: "Swimming", detail: "Morning")],
        weekdays: ["M", "T", "W", "T", "F", "S", "S"],
        texts: Texts(today: "Today", tomorrow: "Tomorrow", nextPlan: "NEXT PLAN",
                     noPlans: "Nothing planned for the next two weeks"),
        colors: Palette(bg: "#FFF3F2F2", txt: "#FF201E1D", txt2: "#FF605D5D",
                        accent: "#FFEC3013", accentTxt: "#FFAE1800", accentLt: "#FFFFC4B8",
                        hairline: "#66201E1D", dark: false)
    )
}

/// "2026-11-26", the way the app stores days.
func dayKey(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

extension Color {
    /// "#AARRGGBB".
    init(argb: String) {
        let hex = argb.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt64(hex, radix: 16) ?? 0xFF000000
        self.init(.sRGB,
                  red: Double((v >> 16) & 0xFF) / 255,
                  green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255,
                  opacity: Double((v >> 24) & 0xFF) / 255)
    }
}

/// The app's typeface (bundled with the widget, see Info.plist UIAppFonts).
private func archivo(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
    let name: String
    switch weight {
    case .heavy, .black: name = "ArchivoRoman-ExtraBold"
    case .bold, .semibold: name = "ArchivoRoman-Bold"
    default: name = "ArchivoRoman-Medium"
    }
    return .custom(name, size: size)
}

// MARK: - Timeline

struct PlaygroundEntry: TimelineEntry {
    let date: Date
    let data: WidgetData?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> PlaygroundEntry {
        PlaygroundEntry(date: Date(), data: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (PlaygroundEntry) -> Void) {
        let data = WidgetData.load() ?? (context.isPreview ? .sample : nil)
        completion(PlaygroundEntry(date: Date(), data: data))
    }

    /// Now, then every midnight of the coming week: the day changes even if
    /// the app is not opened. The app asks for a reload whenever it changes
    /// something.
    func getTimeline(in context: Context, completion: @escaping (Timeline<PlaygroundEntry>) -> Void) {
        let data = WidgetData.load()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var entries = [PlaygroundEntry(date: Date(), data: data)]
        for i in 1...7 {
            if let midnight = calendar.date(byAdding: .day, value: i, to: today) {
                entries.append(PlaygroundEntry(date: midnight, data: data))
            }
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: - Pieces

private struct WidgetColors {
    let bg, txt, txt2, accent, accentTxt, accentLt, hairline: Color

    init(_ p: WidgetData.Palette) {
        bg = Color(argb: p.bg)
        txt = Color(argb: p.txt)
        txt2 = Color(argb: p.txt2)
        accent = Color(argb: p.accent)
        accentTxt = Color(argb: p.accentTxt)
        accentLt = Color(argb: p.accentLt)
        hairline = Color(argb: p.hairline)
    }
}

private struct StreakBlock: View {
    let data: WidgetData
    let day: Date
    let palette: WidgetColors

    var body: some View {
        let streak = data.streaks[dayKey(day)]
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "\(streak?.days ?? 0)")
                    .font(archivo(34, .heavy))
                    .foregroundColor(palette.txt)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(streak?.label ?? "")
                    .font(archivo(9, .bold))
                    .tracking(1)
                    .foregroundColor(palette.txt2)
                    .lineLimit(2)
            }
            if let streak {
                Text(streak.status)
                    .font(archivo(11, streak.atRisk ? .bold : .medium))
                    .foregroundColor(streak.atRisk ? palette.accentTxt : palette.txt2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            WeekStrip(data: data, day: day, palette: palette)
        }
    }
}

/// Monday to Sunday of [day]'s week, marked like the strip on Today.
private struct WeekStrip: View {
    let data: WidgetData
    let day: Date
    let palette: WidgetColors

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: day)
        // Calendar weekday: 1 = Sunday … 7 = Saturday. Days since Monday:
        let sinceMonday = (calendar.component(.weekday, from: today) + 5) % 7
        let monday = calendar.date(byAdding: .day, value: -sinceMonday, to: today) ?? today
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { i in
                let date = calendar.date(byAdding: .day, value: i, to: monday) ?? monday
                let isToday = i == sinceMonday
                VStack(spacing: 4) {
                    Text(i < data.weekdays.count ? data.weekdays[i] : "")
                        .font(archivo(9, .bold))
                        .foregroundColor(isToday ? palette.bg : palette.txt2)
                    mark(data.days[dayKey(date)] ?? 0, isToday: isToday)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(isToday ? palette.txt : Color.clear)
                .opacity(i > sinceMonday ? 0.35 : 1)
            }
        }
    }

    @ViewBuilder
    private func mark(_ count: Int, isToday: Bool) -> some View {
        if count == -1 {
            // Vacation: an outline, as in the app.
            Rectangle()
                .strokeBorder(isToday ? palette.bg : palette.txt, lineWidth: 2)
                .frame(width: 8, height: 8)
        } else if count == 0 {
            Rectangle()
                .strokeBorder(isToday ? palette.bg.opacity(0.5) : palette.hairline, lineWidth: 1.5)
                .frame(width: 8, height: 8)
        } else {
            Rectangle()
                .fill(count >= 2 ? palette.accent : palette.accentLt)
                .frame(width: 8, height: 8)
        }
    }
}

private struct PlanBlock: View {
    let data: WidgetData
    let day: Date
    let palette: WidgetColors
    /// How many plans after the first are listed below it.
    let more: Int

    var body: some View {
        let todayKey = dayKey(day)
        let tomorrowKey = dayKey(Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day)
        let upcoming = data.plans.filter { $0.date >= todayKey }

        VStack(alignment: .leading, spacing: 4) {
            Text(data.texts.nextPlan)
                .font(archivo(9, .bold))
                .tracking(1)
                .foregroundColor(palette.txt2)
            if let next = upcoming.first {
                Text(next.title)
                    .font(archivo(17, .heavy))
                    .foregroundColor(palette.txt)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Text(when(next, todayKey, tomorrowKey))
                    .font(archivo(12, .bold))
                    .foregroundColor(next.date == todayKey ? palette.accentTxt : palette.txt)
                    .lineLimit(1)
                if !next.detail.isEmpty {
                    Text(next.detail)
                        .font(archivo(11))
                        .foregroundColor(palette.txt2)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                ForEach(Array(upcoming.dropFirst().prefix(more).enumerated()), id: \.offset) { _, plan in
                    Rectangle().fill(palette.hairline).frame(height: 1)
                    Text(verbatim: "\(plan.title) · \(when(plan, todayKey, tomorrowKey))")
                        .font(archivo(11, .bold))
                        .foregroundColor(palette.txt2)
                        .lineLimit(1)
                }
            } else {
                Text(data.texts.noPlans)
                    .font(archivo(12))
                    .foregroundColor(palette.txt2)
                    .lineLimit(4)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Today", "Tomorrow" or the day itself.
    private func when(_ plan: WidgetData.Plan, _ todayKey: String, _ tomorrowKey: String) -> String {
        if plan.date == todayKey { return data.texts.today }
        if plan.date == tomorrowKey { return data.texts.tomorrow }
        return plan.day
    }
}

/// Before the app has been opened once.
private struct NoDataView: View {
    var body: some View {
        Text(LocalizedStringKey("widget.empty"))
            .font(archivo(12))
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Widgets

struct StreakWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PlaygroundEntry

    var body: some View {
        if let data = entry.data {
            let palette = WidgetColors(data.colors)
            Group {
                if family == .systemMedium {
                    HStack(alignment: .top, spacing: 14) {
                        StreakBlock(data: data, day: entry.date, palette: palette)
                        Rectangle().fill(palette.hairline).frame(width: 1)
                        PlanBlock(data: data, day: entry.date, palette: palette, more: 1)
                    }
                } else {
                    StreakBlock(data: data, day: entry.date, palette: palette)
                }
            }
            .containerBackground(palette.bg, for: .widget)
        } else {
            NoDataView().containerBackground(.background, for: .widget)
        }
    }
}

struct NextPlanWidgetView: View {
    let entry: PlaygroundEntry

    var body: some View {
        if let data = entry.data {
            let palette = WidgetColors(data.colors)
            PlanBlock(data: data, day: entry.date, palette: palette, more: 1)
                .containerBackground(palette.bg, for: .widget)
        } else {
            NoDataView().containerBackground(.background, for: .widget)
        }
    }
}

struct StreakWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PlaygroundStreak", provider: Provider()) { entry in
            StreakWidgetView(entry: entry)
        }
        .configurationDisplayName(LocalizedStringKey("widget.streak.name"))
        .description(LocalizedStringKey("widget.streak.description"))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct NextPlanWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PlaygroundNextPlan", provider: Provider()) { entry in
            NextPlanWidgetView(entry: entry)
        }
        .configurationDisplayName(LocalizedStringKey("widget.plan.name"))
        .description(LocalizedStringKey("widget.plan.description"))
        .supportedFamilies([.systemSmall])
    }
}

@main
struct PlaygroundWidgets: WidgetBundle {
    var body: some Widget {
        StreakWidget()
        NextPlanWidget()
    }
}
