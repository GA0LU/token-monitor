import AppKit
import MonitorCore
import ServiceManagement
import SwiftUI
import WidgetKit

@MainActor
final class AppModel: ObservableObject {
    static let localInterval: TimeInterval = 60
    static let limitInterval: TimeInterval = 300
    static let accountInterval: TimeInterval = 600
    /// 系统每天大约只给一个小组件 40–70 次后台刷新，所以不能每分钟都请求。
    static let widgetInterval: TimeInterval = 900

    @Published private(set) var snapshot: UsageSnapshot?
    @Published private(set) var isRefreshing = false
    @Published private(set) var statusLineOn = false
    /// nil 表示关闭。默认用 Antigravity，因为它不需要系统权限。
    @Published private(set) var gemini: GeminiSource? = AppModel.savedGemini()
    enum GeminiPage { case choose, login, permission }
    @Published private(set) var geminiPage = GeminiPage.choose
    @Published private(set) var chromeAccess = ChromeAccess.blocked
    let geminiWeb: GeminiWebSession
    @Published private(set) var grokOn = UserDefaults.standard.bool(forKey: "grokBuildLogin")
    /// 已打开终端登录，正在等用户在浏览器里完成。
    @Published private(set) var waitingLogin: Vendor?
    @Published private(set) var savedAccounts: Set<AccountKind> = []
    @Published var message: String?
    @Published private(set) var providers: [ProviderConfig] = []
    enum SettingsTab { case general, providers }
    @Published var settingsTab = SettingsTab.general
    /// 正在添加或修改服务商；nil 表示没有打开表单。
    enum ProviderEditor: Identifiable, Equatable {
        case add, edit(ProviderConfig)
        var id: String { if case .edit(let c) = self { return c.id.uuidString }; return "add" }
    }
    @Published var providerEditor: ProviderEditor?

    private let paths = Paths()
    private let keychain = KeychainStore()
    private let engine: UsageEngine
    private let balances: BalanceEngine
    private let balanceClient = BalanceClient()
    private var lastBalances = Date.distantPast
    private var lastAccounts = Date.distantPast
    private var lastLimits = Date.distantPast
    private var lastWidget = Date.distantPast
    private var lastWidgetContent: [VendorUsage]?
    private var lastWidgetBalances: [ProviderBalance]?
    private var loop: Task<Void, Never>?
    private var refreshAgain = false
    private var loginWait: Task<Void, Never>?

    init() {
        signal(SIGPIPE, SIG_IGN) // Codex 子进程提前退出时不要连带退出
        let web = GeminiWebSession()
        geminiWeb = web
        engine = UsageEngine(paths: paths, credentials: keychain, geminiWeb: { try await web.read() })
        let previous = SnapshotStore.read(UsageSnapshot.self, from: paths.snapshot)?.balances ?? []
        balances = BalanceEngine(secrets: keychain, ledgerFile: paths.spend, previous: previous)
        web.onSignedIn = { [weak self] in self?.googleSignedIn() }
        try? paths.ensureSupport()
        IconExporter.export(to: paths)
        reloadSettings()
        loadProviders()
        loop = Task { [weak self] in
            if let self { await self.balances.setConfigs(self.providers) }
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: UInt64(Self.localInterval * 1_000_000_000))
            }
        }
    }

    /// 只用来离屏检查界面：不刷新，不读设置和钥匙串。
    init(preview: UsageSnapshot?, page: GeminiPage = .choose, providers: [ProviderConfig] = [], tab: SettingsTab = .general) {
        engine = UsageEngine(paths: paths, useCLIs: false)
        geminiWeb = GeminiWebSession(persistent: false)
        balances = BalanceEngine(secrets: keychain)
        self.providers = providers
        settingsTab = tab
        snapshot = preview
        geminiPage = page
    }

    func refresh(force: Bool = false) async {
        // 刷新途中改了设置，结束后立刻再来一次，不等下一分钟。
        guard !isRefreshing else { if force { refreshAgain = true }; return }
        isRefreshing = true
        defer { isRefreshing = false }
        var force = force
        repeat {
            refreshAgain = false
            await refreshOnce(force: force)
            force = refreshAgain
        } while refreshAgain
    }

    private func refreshOnce(force: Bool) async {
        await engine.setGemini(gemini)
        await engine.setGrokApp(enabled: grokOn)
        // 先给出本机数据，不等网络。
        await publish(engine.snapshot(forceLive: force), force: force)
        if force || Date().timeIntervalSince(lastLimits) >= Self.limitInterval {
            lastLimits = Date()
            await engine.refreshLimits()
            await publish(engine.snapshot(), force: force)
        }
        if force || Date().timeIntervalSince(lastAccounts) >= Self.accountInterval {
            lastAccounts = Date()
            await engine.refreshAccounts()
            await publish(engine.snapshot(), force: force)
        }
        if !providers.isEmpty, force || Date().timeIntervalSince(lastBalances) >= Self.accountInterval {
            lastBalances = Date()
            await balances.refresh()
            await publish(engine.snapshot(), force: force)
        }
    }

    private func publish(_ usage: UsageSnapshot, force: Bool) async {
        var s = usage
        s.balances = await balances.balances()
        snapshot = s
        do {
            try paths.ensureSupport()
            try SnapshotStore.write(s, to: paths.snapshot)
        } catch {
            message = "无法保存小组件数据：\(error.localizedDescription)"
            return
        }
        let due = Date().timeIntervalSince(lastWidget) >= Self.widgetInterval
        if force || (due && (s.vendors != lastWidgetContent || s.balances != lastWidgetBalances)) {
            lastWidget = Date()
            lastWidgetContent = s.vendors
            lastWidgetBalances = s.balances
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    // MARK: 设置

    func reloadSettings() {
        statusLineOn = ClaudeStatusLine(paths: paths).isInstalled
        savedAccounts = Set(AccountKind.allCases.filter(keychain.has))
    }

    func setStatusLine(_ on: Bool) {
        let line = ClaudeStatusLine(paths: paths)
        attempt { if on { try line.install() } else { try line.uninstall() } }
    }

    // MARK: 自定义服务商

    private func loadProviders() {
        guard FileManager.default.fileExists(atPath: paths.providers.path) else { return }
        if let list = SnapshotStore.read([ProviderConfig].self, from: paths.providers) { providers = list } else {
            // 读不懂就留一份，不要在下次保存时覆盖掉。
            let kept = paths.support.appendingPathComponent("providers-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: paths.providers, to: kept)
            message = "服务商设置读取失败，原文件已另存为 \(kept.lastPathComponent)"
        }
    }

    private func storeProviders(_ list: [ProviderConfig]) throws {
        try paths.ensureSupport()
        try SnapshotStore.write(list, to: paths.providers)
        providers = list
    }

    func addProvider() {
        settingsTab = .providers
        providerEditor = .add
    }
    func editProvider(_ id: UUID) {
        settingsTab = .providers
        providerEditor = providers.first { $0.id == id }.map(ProviderEditor.edit)
    }
    func isSaved(_ id: UUID) -> Bool { providers.contains { $0.id == id } }

    /// 表单里没有重填密钥时，用已保存的；地址变了就不能沿用。
    func secret(for config: ProviderConfig, typed: ProviderSecret) throws -> ProviderSecret {
        if config.isKeyless == true { return ProviderSecret(key: "") }
        if !typed.key.isEmpty { return typed }
        guard let old = providers.first(where: { $0.id == config.id }), old.origin == config.origin, old.kind == config.kind,
              let saved = try keychain.providerSecret(config.id) else { return typed }
        return saved
    }
    func testProvider(_ config: ProviderConfig, _ secret: ProviderSecret) async throws -> ProviderBalance {
        ProviderBalance(config: config, reading: try await balanceClient.read(config, secret))
    }
    func providerFields(_ config: ProviderConfig, _ secret: ProviderSecret) async throws -> [NumericField] {
        try await balanceClient.fields(config, secret)
    }

    /// `typed` 为空表示密钥没有改。
    func saveProvider(_ config: ProviderConfig, typed: ProviderSecret) async throws {
        if config.isKeyless == true {
            try keychain.deleteProvider(config.id) // 改成不需要密钥后，不留着旧的
        } else if !typed.key.isEmpty {
            let changed = try isSaved(config.id) && keychain.providerSecret(config.id) != typed
            try keychain.save(typed, provider: config.id)
            if changed { await balances.forget(config.id) }
        }
        var list = providers
        if let i = list.firstIndex(where: { $0.id == config.id }) { list[i] = config } else { list.append(config) }
        try storeProviders(list)
        await balances.setConfigs(list)
        Task { await refresh(force: true) }
    }

    /// 手动记录只改数字。
    func updateManual(_ id: UUID, remaining: Double) {
        guard let i = providers.firstIndex(where: { $0.id == id }), providers[i].manual != nil else { return }
        var list = providers
        list[i].manual?.remaining = remaining
        list[i].manual?.updatedAt = Date()
        do { try storeProviders(list); message = nil } catch { message = error.localizedDescription }
        applyProviders()
    }

    func deleteProvider(_ id: UUID) {
        do {
            try storeProviders(providers.filter { $0.id != id })
            try keychain.deleteProvider(id)
            message = nil
        } catch { message = error.localizedDescription }
        applyProviders()
    }
    func moveProviders(from: IndexSet, to: Int) {
        var list = providers
        list.move(fromOffsets: from, toOffset: to)
        do { try storeProviders(list) } catch { message = error.localizedDescription }
        applyProviders()
    }
    private func applyProviders() {
        Task {
            await balances.setConfigs(providers)
            if let s = snapshot { await publish(s, force: true) }
        }
    }

    // MARK: Gemini

    private static func savedGemini() -> GeminiSource? {
        let d = UserDefaults.standard
        guard d.bool(forKey: "geminiLimits") else { return nil }
        return d.string(forKey: "geminiSource").flatMap(GeminiSource.init) ?? .antigravity
    }

    func setGemini(_ source: GeminiSource?) {
        gemini = source
        UserDefaults.standard.set(source != nil, forKey: "geminiLimits")
        if let source { UserDefaults.standard.set(source.rawValue, forKey: "geminiSource") }
        attempt {}
    }

    func showGemini(_ page: GeminiPage) {
        if page != .login { geminiWeb.closeLogin() }
        geminiPage = page
    }

    /// 在来源列表里点了「使用」：能直接用的马上生效，差一步的转到那一步。
    func choose(_ source: GeminiSource) {
        switch source {
        case .antigravity: setGemini(source)
        case .web: showGemini(.login)
        case .chrome:
            setGemini(source)
            chromeAccess = ChromeAccess.check(home: paths.home)
            if chromeAccess == .blocked { showGemini(.permission) }
        }
    }

    private func googleSignedIn() {
        showGemini(.choose)
        setGemini(.web)
    }

    func signOutGoogle() {
        Task {
            await geminiWeb.clear()
            if gemini == .web { setGemini(.antigravity) }
        }
    }

    /// 引导窗口开着时每 2 秒看一次权限，打开后立刻刷新。
    func watchChromeAccess() async {
        while !Task.isCancelled {
            let now = ChromeAccess.check(home: paths.home)
            if now != chromeAccess { chromeAccess = now }
            if now == .allowed { setGemini(.chrome); return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    func relaunch() {
        let c = NSWorkspace.OpenConfiguration()
        c.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { _, error in
            Task { @MainActor in
                if let error { self.message = "无法重新打开：\(error.localizedDescription)" } else { NSApp.terminate(nil) }
            }
        }
    }

    func setGrok(_ on: Bool) {
        grokOn = on
        UserDefaults.standard.set(on, forKey: "grokBuildLogin")
        attempt {}
    }

    /// 在终端里运行各家官方的登录命令，完成后自动刷新。app 不接触登录信息。
    func login(_ vendor: Vendor) {
        let home = paths.home
        let started = Date()
        let script: String, isDone: @Sendable () -> Bool
        switch vendor {
        case .claude:
            guard let b = ClaudeCLI.findBinary(home: home) else { message = "没有找到 Claude Code，请先安装 Claude 桌面版"; return }
            script = ClaudeCLI.loginScript(binary: b)
            isDone = { ClaudeCLI.isSignedIn(binary: b) == true }
        case .openai:
            guard let b = CodexAppServer.findBinary(home: home) else { message = "没有找到 Codex，请先安装 ChatGPT 桌面版"; return }
            script = CodexAppServer.loginScript(binary: b)
            isDone = { (try? CodexAppServer.readLimits(binary: b)) != nil }
        case .gemini:
            guard let b = AntigravityCLI.findBinary(home: home) else { message = "没有找到 Antigravity 命令行工具"; return }
            script = AntigravityCLI.loginScript(binary: b)
            isDone = { AntigravityCLI.isReady(home: home) }
        case .grok:
            guard let b = GrokLimits.findBinary(home: home) else { message = "没有找到 Grok 命令行工具"; return }
            script = GrokLimits.loginScript(binary: b)
            isDone = { GrokLimits.loginDate(home: home).map { $0 > started } ?? false }
        }
        let file = paths.support.appendingPathComponent("\(vendor.rawValue)-login.command")
        do {
            try paths.ensureSupport()
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch { message = "无法打开登录：\(error.localizedDescription)"; return }
        guard NSWorkspace.shared.open(file) else { message = "无法打开终端"; return }
        message = nil
        waitingLogin = vendor
        loginWait?.cancel()
        loginWait = Task { [weak self] in
            for _ in 0..<120 { // 最多等 10 分钟
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { return }
                if await Task.detached(operation: isDone).value { break }
            }
            guard !Task.isCancelled else { return }
            self?.waitingLogin = nil
            await self?.refresh(force: true)
        }
    }

    func save(_ key: String, for kind: AccountKind) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        attempt { try keychain.save(key, for: kind) }
    }

    func remove(_ kind: AccountKind) { attempt { try keychain.delete(kind) } }

    private func attempt(_ work: () throws -> Void) {
        do { try work(); message = nil } catch { message = error.localizedDescription }
        reloadSettings()
        lastAccounts = .distantPast
        lastLimits = .distantPast // 正在刷新时由下一轮补上
        Task { await refresh(force: true) }
    }

    var launchesAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { message = "登录时启动：\(error.localizedDescription)" }
        }
    }
}
