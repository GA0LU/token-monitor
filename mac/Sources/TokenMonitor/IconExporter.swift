import AppKit
import MonitorCore
import MonitorUI
import SwiftUI

/// 从本机已安装的应用取图标，供界面和小组件显示。
enum IconExporter {
    private static let apps: [Vendor: [String]] = [
        .claude: ["Claude"], .openai: ["ChatGPT", "Codex"], .gemini: ["Gemini", "Google Gemini"], .grok: ["Grok", "Grok Bot"],
    ]

    static func export(to paths: Paths) {
        let folders = ["/Applications", paths.home.path + "/Applications", paths.home.path + "/Applications/Chrome Apps.localized"]
        for (vendor, names) in apps {
            let found = names.flatMap { n in folders.map { "\($0)/\(n).app" } }.first { FileManager.default.fileExists(atPath: $0) }
            guard let found, let png = png(NSWorkspace.shared.icon(forFile: found)) else {
                try? FileManager.default.removeItem(at: paths.icon(vendor)); continue
            }
            try? png.write(to: paths.icon(vendor), options: .atomic)
        }
    }

    private static func png(_ icon: NSImage) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
        return rep.representation(using: .png, properties: [:])
    }
}

/// `TokenMonitor --render 目录 [--sample]`：把小组件、主窗口、菜单栏和设置画成 PNG，用来检查外观。不会启动界面。
/// 默认用真实快照；加 --sample 用示例数据检查高用量和长文字，文件名带 sample。
@MainActor
enum PreviewRenderer {
    static func run(_ folder: String, sample: Bool) {
        let snapshot = sample ? sampleSnapshot() : SnapshotStore.read(UsageSnapshot.self, from: Paths().snapshot)
        let prefix = sample ? "sample-" : ""
        let sizes: [WidgetContent.Size: CGSize] = [.small: .init(width: 170, height: 170), .medium: .init(width: 364, height: 170), .large: .init(width: 364, height: 382)]
        for (size, box) in sizes {
            for scheme in [ColorScheme.light, .dark] {
              for choice in sample && size == .small ? [nil, "claude"] + (snapshot?.balances ?? []).prefix(2).map(\.id.uuidString) : [String?.none] {
                let view = WidgetContent(snapshot: snapshot, now: Date(), size: size, choice: choice)
                    .padding(16).frame(width: box.width, height: box.height)
                    .background(scheme == .dark ? Color(white: 0.12) : .white, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .environment(\.colorScheme, scheme)
                let r = ImageRenderer(content: view)
                r.scale = 2
                guard let cg = r.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { continue }
                let part = choice.map { c in "-" + (snapshot?.balances?.first { $0.id.uuidString == c }?.kind.rawValue ?? c) } ?? ""
                try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(prefix)\(size.rawValue)\(part)-\(scheme == .dark ? "dark" : "light").png"))
              }
            }
        }
        let model = AppModel(preview: snapshot)
        _ = NSApplication.shared
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            window(MainView().environmentObject(model), CGSize(width: 620, height: sample ? 860 : 460), dark, "\(folder)/\(prefix)window-\(mode).png")
            window(MenuContent().environmentObject(model), nil, dark, "\(folder)/\(prefix)menu-\(mode).png")
            if sample {
                let list = AppModel(preview: snapshot, providers: sampleConfigs, tab: .providers)
                window(ProviderSettings().frame(width: 520).environmentObject(list), nil, dark, "\(folder)/\(prefix)providers-\(mode).png")
                window(ProviderSettings().frame(width: 520).environmentObject(AppModel(preview: nil)), nil, dark, "\(folder)/\(prefix)providers-empty-\(mode).png")
                for (name, query) in [("picker", ""), ("picker-search", "智谱"), ("picker-none", "某某中转站")] {
                    window(ProviderPicker(query: .constant(query)) { _ in }.environmentObject(model), nil, dark, "\(folder)/\(prefix)\(name)-\(mode).png")
                }
                for kind in [ProviderKind.deepseek, .tencent, .newapi, .openaiCosts] {
                    window(ProviderForm(config: ProviderConfig(kind: kind, name: ""), isNew: true, back: {}).environmentObject(model), nil, dark, "\(folder)/\(prefix)add-\(kind.rawValue)-\(mode).png")
                }
                window(ManualForm(config: manualConfig(Date()), isNew: true, back: {}).environmentObject(model), CGSize(width: 480, height: 700), dark, "\(folder)/\(prefix)add-manual-\(mode).png")
                var custom = ProviderConfig(kind: .custom, name: "我的中转站"); custom.tint = "purple"
                custom.custom.url = "https://api.example.com/v1/me"; custom.custom.remainingPath = "data.quota"; custom.custom.multiplier = 0.01
                let reading = BalanceReading(amounts: [Money(currency: "CNY", remaining: 42.5)], observedAt: Date())
                window(ProviderForm(config: custom, isNew: true, back: {}, fields: [.init(path: "data.quota", value: 4250), .init(path: "data.used", value: 750)],
                                    result: ProviderBalance(config: custom, reading: reading)).environmentObject(model), CGSize(width: 480, height: 860), dark, "\(folder)/\(prefix)add-custom-\(mode).png")
                let more = moreSnapshot()
                window(MainView().environmentObject(AppModel(preview: more)), CGSize(width: 900, height: 1240), dark, "\(folder)/\(prefix)more-window-\(mode).png")
                window(MenuContent().environmentObject(AppModel(preview: more)), nil, dark, "\(folder)/\(prefix)more-menu-\(mode).png")
                for size in [WidgetContent.Size.medium, .large] {
                    window(WidgetContent(snapshot: more, now: Date(), size: size).padding(16), sizes[size], dark, "\(folder)/\(prefix)more-\(size.rawValue)-\(mode).png")
                }
                window(MainView().environmentObject(AppModel(preview: stepSnapshot())), CGSize(width: 620, height: 640), dark, "\(folder)/\(prefix)steps-\(mode).png")
                window(GeminiSetupView(showsFullDisk: true).environmentObject(AppModel(preview: nil, page: .permission)), nil, dark, "\(folder)/\(prefix)gemini-fulldisk-\(mode).png")
                for (page, name) in [(AppModel.GeminiPage.choose, "choose"), (.permission, "permission")] {
                    window(GeminiSetupView().environmentObject(AppModel(preview: nil, page: page)), nil, dark, "\(folder)/\(prefix)gemini-\(name)-\(mode).png")
                }
            }
            if sample {
                let edge = edgeSnapshot()
                window(MainView().environmentObject(AppModel(preview: edge)), CGSize(width: 620, height: 520), dark, "\(folder)/\(prefix)edge-window-\(mode).png")
                window(MenuContent().environmentObject(AppModel(preview: edge)), nil, dark, "\(folder)/\(prefix)edge-menu-\(mode).png")
                for (size, box) in sizes {
                    window(WidgetContent(snapshot: edge, now: Date(), size: size).padding(16), box, dark, "\(folder)/\(prefix)edge-\(size.rawValue)-\(mode).png")
                }
                window(WidgetContent(snapshot: edge, now: Date(), size: .small, choice: "gemini").padding(16), sizes[.small], dark, "\(folder)/\(prefix)edge-small-gemini-\(mode).png")
            }
            window(SettingsView().environmentObject(model), nil, dark, "\(folder)/\(prefix)settings-\(mode).png")
        }
    }

    /// ImageRenderer 画不出滚动视图和系统控件，所以放进一个不显示的窗口再取图。玻璃效果由系统合成，这里画不出来。
    private static func window(_ view: some View, _ size: CGSize?, _ dark: Bool, _ path: String) {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let box = size ?? host.fittingSize
        host.sizingOptions = []
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: box), styleMask: [.titled], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.contentView = host
        w.setContentSize(box)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * 2), pixelsHigh: Int(host.bounds.height * 2), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private static let sampleConfigs: [ProviderConfig] = {
        var deepseek = ProviderConfig(kind: .deepseek, name: "DeepSeek"); deepseek.lowLine = 10
        var aliyun = ProviderConfig(kind: .aliyun, name: "阿里云账号"); aliyun.lowLine = 20
        let openrouter = ProviderConfig(kind: .openrouter, name: "OpenRouter")
        var kimi = ProviderConfig(kind: .kimi, name: "Kimi 工作"); kimi.lowLine = 5
        return [deepseek, aliyun, openrouter, kimi]
    }()

    /// 正常、偏低、有总额和接口花费、这次没读到。
    private static func sampleBalances(_ now: Date) -> [ProviderBalance] {
        func reading(_ m: Money, _ ago: TimeInterval = 120) -> BalanceReading { BalanceReading(amounts: [m], observedAt: now.addingTimeInterval(-ago)) }
        var router = reading(Money(currency: "USD", remaining: 74.5, used: 25.5, total: 100)); router.spend = [.init("今天花费", 1.5)]
        var failed = ProviderBalance(config: sampleConfigs[3], reading: reading(Money(currency: "CNY", remaining: 31.08), 90_000), error: "密钥无效或已过期")
        failed.needsKey = true
        return [ProviderBalance(config: sampleConfigs[0], reading: reading(Money(currency: "CNY", remaining: 86.2)),
                                estimate: SpendEstimate(since: now.addingTimeInterval(-300_000), today: 2.31, last7Days: 11.4)),
                ProviderBalance(config: sampleConfigs[1], reading: reading(Money(currency: "CNY", remaining: 8.4)),
                                estimate: SpendEstimate(since: now.addingTimeInterval(-300_000), today: 0.6, last7Days: 4)),
                ProviderBalance(config: sampleConfigs[2], reading: router), failed]
    }

    private static func manualConfig(_ now: Date) -> ProviderConfig {
        var c = ProviderConfig(kind: .manual, name: "Gemini API"); c.icon = "gemini-color"; c.currency = "USD"; c.website = "https://aistudio.google.com/usage"
        c.manual = ManualRecord(remaining: 212.4, total: 300, endsAt: now.addingTimeInterval(24 * 86400), updatedAt: now.addingTimeInterval(-3 * 86400), startedAt: now.addingTimeInterval(-6 * 86400))
        return c
    }

    /// 0.7 新增的各类卡片：套餐限额、只有花费、积分、中转站、手动记录、用错密钥。
    private static func moreSnapshot() -> UsageSnapshot {
        let now = Date()
        func card(_ kind: ProviderKind, _ name: String? = nil, _ amounts: [Money] = [], change: (inout BalanceReading) -> Void = { _ in }) -> ProviderBalance {
            var r = BalanceReading(amounts: amounts, observedAt: now.addingTimeInterval(-120)); change(&r)
            return ProviderBalance(config: ProviderConfig(kind: kind, name: name ?? kind.title), reading: r)
        }
        func plan(_ kind: ProviderKind, _ short: Double, _ week: Double) -> ProviderBalance {
            card(kind) { $0.windows = [.init(minutes: 300, usedPercent: short, resetsAt: now.addingTimeInterval(7800)), .init(minutes: 10080, usedPercent: week, resetsAt: now.addingTimeInterval(300_000))] }
        }
        func manual(_ name: String, _ unit: String, _ record: ManualRecord, tint: String? = nil, site: String? = nil) -> ProviderBalance {
            var c = ProviderConfig(kind: .manual, name: name); c.currency = unit; c.tint = tint; c.website = site; c.manual = record
            return ProviderBalance(config: c, reading: c.manualReading)
        }
        let gemini = manualConfig(now)
        var wrongKey = ProviderBalance(config: ProviderConfig(kind: .minimax, name: "MiniMax"), error: "密钥无效或已过期。" + ProviderKind.minimax.info.keyHint!)
        wrongKey.needsKey = true
        return UsageSnapshot(generatedAt: now, vendors: sampleSnapshot().vendors, balances: [
            plan(.kimiCode, 38, 71), plan(.glmPlan, 92, 45), ProviderBalance(config: gemini, reading: gemini.manualReading),
            card(.openaiCosts, nil, [Money(currency: "USD", used: 48.27)]) { $0.isMonthly = true },
            card(.elevenlabs, nil, [Money(currency: "字符", remaining: 82_769, used: 17_231, total: 100_000)]) { $0.period = BalancePeriod(start: now.addingTimeInterval(-10 * 86400), end: now.addingTimeInterval(20 * 86400), resets: true) },
            card(.newapi, "公司中转站", [Money(currency: "USD", remaining: 8.2, used: 11.8, total: 20)]),
            card(.venice, nil, [Money(currency: "USD", remaining: 25), Money(currency: "DIEM", remaining: 90.5, total: 100)]),
            card(.poe, nil, [Money(currency: "积分", remaining: 295_000)]),
            manual("画图会员", "次", ManualRecord(remaining: 120, updatedAt: now.addingTimeInterval(-9 * 86400)), tint: "purple", site: "https://example.com"),
            manual("旧套餐", "积分", ManualRecord(remaining: 40, total: 500, endsAt: now.addingTimeInterval(-3600), updatedAt: now.addingTimeInterval(-20 * 86400)), tint: "orange"),
            wrongKey])
    }

    /// 每家各放一种「差一步」的状态，检查文字和按钮。
    private static func stepSnapshot() -> UsageSnapshot {
        let rows: [(Vendor, SourceStatus.State, String, SetupStep)] = [
            (.claude, .needsSetup, "还差一步：Claude 桌面版的登录不能共用，需要单独登录一次", .signIn),
            (.openai, .error, "Codex 没有在 15 秒内返回额度", .retry),
            (.gemini, .needsSetup, LimitFailure.chromeBlocked, .grantAccess),
            (.grok, .needsSetup, "新版 Grok Build 把登录加密保存了，读不到。用 Grok 官方命令行工具登录一次就能显示", .signIn)]
        return UsageSnapshot(generatedAt: Date(), vendors: rows.map { vendor, state, text, step in
            var v = VendorUsage(vendor: vendor)
            v.statuses = [.init("订阅额度", state, text, step: step)]
            return v
        })
    }

    /// 倒计时的边界情况：最后几分钟、刚重置、最长文字、还没开始、已过重置时间、推算的时间。
    private static func edgeSnapshot() -> UsageSnapshot {
        let now = Date(), week = 604_800.0
        let rows: [(Vendor, [LimitWindow])] = [
            (.claude, [.init(minutes: 300, usedPercent: 97, resetsAt: now.addingTimeInterval(400)), .init(minutes: 10080, usedPercent: 0, resetsAt: now.addingTimeInterval(week))]),
            (.openai, [.init(minutes: 300, usedPercent: 0, resetsAt: nil), .init(minutes: 10080, usedPercent: 40, resetsAt: now.addingTimeInterval(week - 60))]),
            (.gemini, [.init(minutes: 300, usedPercent: 60, resetsAt: now.addingTimeInterval(-60)), .init(minutes: 10080, usedPercent: 91, resetsAt: now.addingTimeInterval(86_340))]),
            (.grok, [.init(minutes: 10080, usedPercent: 12, resetsAt: now.addingTimeInterval(week - 60), resetIsEstimated: true)])]
        return UsageSnapshot(generatedAt: now, vendors: rows.map { vendor, windows in
            var v = VendorUsage(vendor: vendor); v.limits = LimitReading(windows: windows, observedAt: now, source: "示例数据")
            v.statuses = [.init("订阅额度", .ok, "示例数据")]; return v
        })
    }

    private static func sampleSnapshot() -> UsageSnapshot {
        let now = Date()
        let used: [(Vendor, [(Int, Double)])] = [(.claude, [(300, 78), (10080, 41)]), (.openai, [(300, 100), (10080, 93)]),
                                                  (.gemini, [(300, 0), (10080, 12)]), (.grok, [(10080, 56)])]
        return UsageSnapshot(generatedAt: now, vendors: used.map { vendor, windows in
            var v = VendorUsage(vendor: vendor)
            v.limits = LimitReading(windows: windows.map { LimitWindow(minutes: $0.0, usedPercent: $0.1, resetsAt: now.addingTimeInterval($0.0 == 300 ? 9000 : 420_000), resetIsEstimated: vendor == .grok ? true : nil) },
                                    observedAt: now, source: "示例数据")
            v.statuses = [.init("订阅额度", .ok, "示例数据")]
            return v
        }, balances: sampleBalances(now))
    }
}
