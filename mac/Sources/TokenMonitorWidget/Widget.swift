import MonitorCore
import MonitorUI
import os
import SwiftUI
import WidgetKit

struct UsageEntry: TimelineEntry {
    let date: Date
    let snapshot: UsageSnapshot?
}

/// 只记录条数、大小和耗时，不含账号信息。查看：log show --predicate 'subsystem == "local.tokenmonitor.widget"' --info
private let log = Logger(subsystem: "local.tokenmonitor.widget", category: "timeline")

struct UsageProvider: TimelineProvider {
    private static var file: URL { Paths(home: Paths.realHome()).snapshot }

    /// 不读文件，立刻返回。
    func placeholder(in context: Context) -> UsageEntry { UsageEntry(date: Date(), snapshot: nil) }

    func getSnapshot(in context: Context, completion: @escaping (UsageEntry) -> Void) {
        let s = SnapshotStore.read(UsageSnapshot.self, from: Self.file)
        log.notice("snapshot family=\(context.family.rawValue) readable=\(s != nil)")
        completion(UsageEntry(date: Date(), snapshot: s))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<UsageEntry>) -> Void) {
        let now = Date(), s = SnapshotStore.read(UsageSnapshot.self, from: Self.file)
        let shown = (s?.balances ?? []).filter(\.showsInWidget).compactMap(\.reading)
        let resets = (s?.vendors.flatMap { $0.limits?.windows ?? [] } ?? []) + shown.flatMap { $0.windows ?? [] }
        let dates = WidgetSchedule.dates(resets: resets.compactMap(\.resetsAt) + shown.compactMap { $0.period?.end },
                                         staleAt: s?.generatedAt.addingTimeInterval(WidgetContent.staleAfter + 1), now: now)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: Self.file.path)[.size] as? Int) ?? 0
        let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        log.notice("timeline build=\(version, privacy: .public) family=\(context.family.rawValue) readable=\(s != nil) bytes=\(bytes) entries=\(dates.count) ms=\(Int(Date().timeIntervalSince(now) * 1000))")
        // 读不到时也返回条目，界面会显示「打开 Token Monitor」，不会空白。
        completion(Timeline(entries: dates.map { UsageEntry(date: $0, snapshot: s) }, policy: .after(now.addingTimeInterval(15 * 60))))
    }
}

struct UsageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: UsageEntry

    var body: some View {
        WidgetContent(snapshot: entry.snapshot, now: entry.date,
                      size: family == .systemSmall ? .small : family == .systemMedium ? .medium : .large)
            // 透明、着色外观下系统会移走这个背景，换成玻璃。
            .containerBackground(.background, for: .widget)
    }
}

struct UsageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "local.tokenmonitor.usage", provider: UsageProvider()) { UsageWidgetView(entry: $0) }
            .configurationDisplayName("AI 用量")
            .description("显示 Claude、OpenAI、Gemini、Grok 的剩余额度，以及自定义服务商的余额。")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct TokenMonitorWidgets: WidgetBundle {
    var body: some Widget { UsageWidget() }
}
