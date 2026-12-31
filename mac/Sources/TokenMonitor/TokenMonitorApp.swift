import MonitorCore
import MonitorUI
import SwiftUI

@main
enum Entry {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render"), args.count > i + 1 { PreviewRenderer.run(args[i + 1], sample: args.contains("--sample")) }
        else { TokenMonitorApp.main() }
    }
}

struct TokenMonitorApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Token Monitor", id: "main") {
            MainView().environmentObject(model)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 620, height: 460)
        MenuBarExtra("Token Monitor", systemImage: "gauge.with.dots.needle.50percent") {
            MenuContent().environmentObject(model)
        }
        .menuBarExtraStyle(.window)
        Window("连接 Gemini", id: "gemini") {
            GeminiSetupView().environmentObject(model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehaviorSuppressed()
        Settings { SettingsView().environmentObject(model) }
    }
}

private struct RefreshButton: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Button { Task { await model.refresh(force: true) } } label: { Label("刷新", systemImage: "arrow.clockwise") }
            .disabled(model.isRefreshing).help("立即刷新")
    }
}

private struct AddProviderButton: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Button { model.addProvider(); openSettings() } label: { Label("添加服务商", systemImage: "plus") }.help("添加 API 余额、套餐限额或手动记录")
    }
}

// MARK: 主窗口

struct MainView: View {
    @EnvironmentObject private var model: AppModel
    private let columns = [GridItem(.adaptive(minimum: 260), spacing: 16)]

    var body: some View {
        ScrollView {
            if let s = model.snapshot {
                TimelineView(.everyMinute) { _ in
                    // 时间线给的是这一分钟的开头，直接用它会多算不到一分钟。
                    let now = Date()
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(s.vendors) { VendorCard(usage: $0, now: now) }
                        ForEach(s.balances ?? []) { BalanceCard(balance: $0, now: now) }
                    }
                }
                .padding(20)
            } else {
                ProgressView("正在读取用量").padding(.top, 140).frame(maxWidth: .infinity)
            }
        }
        .frame(minWidth: 320, minHeight: 360)
        .navigationTitle("剩余用量")
        .navigationSubtitle(model.message ?? model.snapshot.map { "更新于 \($0.generatedAt.formatted(date: .omitted, time: .shortened))" } ?? "")
        .toolbar {
            ToolbarItemGroup {
                AddProviderButton()
                RefreshButton()
                SettingsLink { Label("设置", systemImage: "gearshape") }
            }
        }
    }
}

struct VendorCard: View {
    let usage: VendorUsage, now: Date
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                VendorIcon(usage.vendor, size: 28)
                Text(usage.vendor.name).font(.title3.weight(.semibold))
                Spacer()
                Button { showsDetails.toggle() } label: {
                    Image(systemName: usage.statuses.contains { $0.state == .error } ? "exclamationmark.triangle" : "info.circle")
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary).help("数据来源和明细")
                .popover(isPresented: $showsDetails, arrowEdge: .bottom) { VendorDetails(usage: usage) }
            }
            if let windows = usage.limits?.windows, !windows.isEmpty {
                ForEach(windows, id: \.minutes) { LimitBar($0, now: now) }
                if usage.vendor == .gemini, let source = usage.limits?.source { Text("来自 \(source)").font(.caption).foregroundStyle(.secondary) }
                if usage.needsAttention { LimitSetup(usage: usage) }
            } else {
                LimitSetup(usage: usage)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
        // 玻璃材质留给工具栏等控件，内容卡片用普通底色，文字更清楚。
        .background(.quinary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// 自定义服务商的余额卡片。
struct BalanceCard: View {
    let balance: ProviderBalance, now: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProviderBadge(balance, size: 28)
                Text(balance.name).font(.title3.weight(.semibold)).lineLimit(1)
                Spacer()
                if balance.name != balance.kind.title, balance.kind != .manual { Text(balance.kind.title).font(.caption).foregroundStyle(.secondary) }
            }
            BalanceSummary(balance, now: now, isLarge: true)
            BalanceProblem(balance: balance)
            BalanceActions(balance: balance)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// 没读到时说明原因，并给出能点的下一步。
struct BalanceProblem: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings
    let balance: ProviderBalance
    var body: some View {
        if let e = balance.error {
            VStack(alignment: .leading, spacing: 8) {
                Text(balance.reading == nil ? e : "\(e)。显示的是上次的数字").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if balance.needsKey { Button("更换密钥") { model.editProvider(balance.id); openSettings(); NSApp.activate() } }
                    Button("重试") { Task { await model.refresh(force: true) } }.disabled(model.isRefreshing)
                }
                .controlSize(.small)
            }
        }
    }
}

/// 手动记录改数字，以及打开用户填的官网。
struct BalanceActions: View {
    @EnvironmentObject private var model: AppModel
    let balance: ProviderBalance
    @State private var isEditing = false
    @State private var value: Double?
    var body: some View {
        let site = balance.website.flatMap(ProviderLink.url)
        if balance.kind == .manual || site != nil {
            HStack(spacing: 8) {
                if balance.kind == .manual {
                    Button("更新数字") { value = balance.manual?.remaining; isEditing = true }
                        .popover(isPresented: $isEditing, arrowEdge: .bottom) { editor }
                }
                if let site { Button("打开官网") { NSWorkspace.shared.open(site) } }
            }
            .controlSize(.small)
        }
    }
    private var editor: some View {
        HStack(spacing: 8) {
            Text("剩余").foregroundStyle(.secondary)
            TextField("剩余", value: $value, format: .number).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 110).onSubmit(save)
            Text(balance.reading?.main?.currency ?? "").foregroundStyle(.secondary)
            Button("保存", action: save).buttonStyle(.borderedProminent).disabled(value == nil)
        }
        .padding(14)
    }
    private func save() {
        guard let value, value.isFinite else { return }
        model.updateManual(balance.id, remaining: value)
        isEditing = false
    }
}

enum ProviderLink {
    /// 只打开普通网页，不打开别的协议。
    static func url(_ s: String) -> URL? {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), ["https", "http"].contains(u.scheme?.lowercased()), u.host?.isEmpty == false else { return nil }
        return u
    }
}

/// 没有额度或读取失败时，说明差哪一步，并给出能直接点的按钮。
struct LimitSetup: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    let usage: VendorUsage

    private var status: SourceStatus? { usage.statuses.first { $0.name == "订阅额度" } }
    private var isWaiting: Bool { model.waitingLogin == usage.vendor }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(isWaiting ? "请在浏览器里完成登录，完成后会自动显示" : status?.message ?? "正在读取")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if !isWaiting, let next { Button(next.title, action: next.run) }
                if status?.step != nil, usage.vendor == .gemini, status?.step != .chooseSource { Button("换一种方式") { openGemini(.choose) } }
                if status?.step == .retry || status?.step == .install { Button("重试") { Task { await model.refresh(force: true) } }.disabled(model.isRefreshing) }
                if isWaiting || (status?.step != nil && model.isRefreshing) { ProgressView().controlSize(.small) }
            }
            .controlSize(.small)
        }
    }

    private var next: (title: String, run: () -> Void)? {
        guard let step = status?.step else { return nil }
        switch (step, usage.vendor) {
        case (.retry, _): return nil
        case (.chooseSource, _): return ("选择读取方式", { openGemini(.choose) })
        case (.grantAccess, _): return ("开启权限", { openGemini(.permission) })
        case (.install, .claude): return ("下载 Claude", open("https://claude.com/download"))
        case (.install, .openai): return ("下载 ChatGPT", open("https://chatgpt.com/download"))
        case (.install, .gemini): return ("安装说明", { NSWorkspace.shared.open(AntigravityCLI.installPage) })
        case (.install, .grok): return ("安装说明", open("https://x.ai/cli"))
        case (.signIn, .gemini) where model.gemini == .web: return ("登录 Google", { openGemini(.login) })
        case (.signIn, .gemini) where model.gemini == .chrome: return ("打开 Gemini 网页", open("https://gemini.google.com/usage"))
        case (.signIn, .gemini): return ("登录 Antigravity", { model.login(.gemini) })
        case (.signIn, .grok): // 旧的共享池方式读不到时也走这里，电脑上可能还没装命令行工具
            return GrokLimits.findBinary(home: Paths().home) == nil ? ("安装说明", open("https://x.ai/cli")) : ("登录 Grok", { model.login(.grok) })
        case (.signIn, .claude): return ("登录 Claude", { model.login(.claude) })
        case (.signIn, .openai): return ("登录 Codex", { model.login(.openai) })
        }
    }

    private func open(_ url: String) -> () -> Void { { NSWorkspace.shared.open(URL(string: url)!) } }
    private func openGemini(_ page: AppModel.GeminiPage) {
        model.showGemini(page)
        openWindow(id: "gemini")
        NSApp.activate()
    }
}

enum Consent {
    static let grok = "会读取 Grok Build（原 Cursor）保存的登录令牌，只发给 cursor.com 查用量，不保存。新版 Grok Build 把登录加密了，这种方式只适用于旧版。"
}

struct VendorDetails: View {
    let usage: VendorUsage
    var body: some View {
        Form {
            if let today = usage.today, let week = usage.last7Days {
                Section("本机 token") {
                    LabeledContent("今天", value: Format.tokens(today.total))
                    LabeledContent("近 7 天", value: Format.tokens(week.total))
                    ForEach(usage.models.prefix(5), id: \.model) { LabeledContent($0.model, value: Format.tokens($0.tokens)).foregroundStyle(.secondary) }
                }
            }
            if let a = usage.account {
                Section("API 账单") {
                    LabeledContent("本月费用", value: a.monthCostUSD.map(Format.usd) ?? "暂无")
                    if let b = a.balanceUSD { LabeledContent("余额", value: Format.usd(b)) }
                }
            }
            Section("数据来源") { ForEach(usage.statuses, id: \.name) { StatusRow(status: $0) } }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
        .frame(width: 320, height: 340)
    }
}

struct StatusRow: View {
    let status: SourceStatus
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(status.name)
            Text(status.message).font(.caption).foregroundStyle(status.state == .error ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: 菜单栏

struct MenuContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            // 服务商很多时改成滚动，避免超出屏幕。
            if extras.count > 4 { ScrollView { rows }.frame(height: 640) } else { rows }
            if model.snapshot == nil { ProgressView().controlSize(.small).padding(30) }
            Divider().padding(.horizontal, 14)
            HStack(spacing: 14) {
                Button("打开 Token Monitor") { openWindow(id: "main"); NSApp.activate() }
                Spacer()
                RefreshButton().labelStyle(.iconOnly)
                SettingsLink { Image(systemName: "gearshape") }.help("设置")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("退出")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .padding(.top, 6)
        .frame(width: 330)
    }

    private var extras: [ProviderBalance] { (model.snapshot?.balances ?? []).filter(\.showsInMenu) }
    /// 菜单开着时，倒计时每分钟走一次。
    private var rows: some View { TimelineView(.everyMinute) { _ in rows(now: Date()) } }
    private func rows(now: Date) -> some View {
        VStack(spacing: 0) {
            ForEach(model.snapshot?.vendors ?? []) { v in
                HStack(spacing: 12) {
                    VendorIcon(v.vendor, size: 32)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(v.vendor.name).font(.headline)
                        if let windows = v.limits?.windows, !windows.isEmpty {
                            HStack(alignment: .top, spacing: 14) { ForEach(windows, id: \.minutes) { LimitBar($0, now: now) } }
                            if v.needsAttention { LimitSetup(usage: v) }
                        } else {
                            LimitSetup(usage: v)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            ForEach(extras) { b in
                HStack(spacing: 12) {
                    ProviderBadge(b, size: 32)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(b.name).font(.headline).lineLimit(1)
                        BalanceSummary(b, now: now, isLarge: false)
                        BalanceProblem(balance: b)
                        if b.kind == .manual { BalanceActions(balance: b) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
    }
}

extension VendorUsage {
    /// 有上次的数字，但这次没读到。
    var needsAttention: Bool { statuses.contains { $0.name == "订阅额度" && $0.step != nil } }
}

extension Scene {
    /// 辅助窗口不要在启动时自己打开（macOS 15 起才有这个设置；更早的系统只会打开第一个窗口）。
    func defaultLaunchBehaviorSuppressed() -> some Scene {
        if #available(macOS 15, *) { return defaultLaunchBehavior(.suppressed).restorationBehavior(.disabled) } else { return self }
    }
}
