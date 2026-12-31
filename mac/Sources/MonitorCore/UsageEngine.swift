import Foundation

/// 用应用内登录窗口的会话查询。没登录时抛 `GeminiWebUsage.NotSignedIn`。
public typealias GeminiWebReader = @Sendable () async throws -> LimitReading

public actor UsageEngine {
    let paths: Paths
    let client: AccountClient
    let credentials: CredentialStore
    let calendar: Calendar
    let useCLIs: Bool

    private let claude = JSONLScanner<ClaudeLineParser>()
    private let codex = JSONLScanner<CodexLineParser>()
    private let grok = JSONLScanner<GrokLineParser>()
    private var geminiCache: [String: (size: UInt64, modified: Date, records: [TokenRecord])] = [:]

    private var codexLive: LimitReading?
    private var codexError: String?
    private var codexSignedOut = false
    private var codexCheckedAt = Date.distantPast
    private var accounts: [AccountKind: AccountReading] = [:]
    private var accountErrors: [AccountKind: String] = [:]
    private var configured: Set<AccountKind> = []

    private var claudeLive: LimitReading?
    private var claudeError: String?
    private var claudeCheckedAt = Date.distantPast
    private var claudeSignedOut = false
    private var geminiSource: GeminiSource?
    private let geminiWeb: GeminiWebReader?
    private var grokAppEnabled = false
    private let poolFetch: HTTPFetch
    private var webLimits: [Vendor: LimitReading] = [:]
    private var webErrors: [Vendor: LimitFailure] = [:]
    #if canImport(CommonCrypto)
    private let geminiReader = GeminiLimits()
    #endif

    public init(paths: Paths = Paths(), client: AccountClient = AccountClient(), credentials: CredentialStore = NoCredentials(),
                calendar: Calendar = .current, useCLIs: Bool = true, poolFetch: HTTPFetch? = nil, geminiWeb: GeminiWebReader? = nil) {
        self.paths = paths; self.client = client; self.credentials = credentials
        self.calendar = calendar; self.useCLIs = useCLIs; self.poolFetch = poolFetch ?? SharedPoolLimits.live; self.geminiWeb = geminiWeb
    }

    /// 联网查询账单。失败时保留上次的数字，并在状态里写明错误。
    public func refreshAccounts(now: Date = Date()) async {
        for kind in AccountKind.allCases {
            do {
                guard let key = try credentials.secret(for: kind) else {
                    configured.remove(kind); accounts[kind] = nil; accountErrors[kind] = nil
                    continue
                }
                configured.insert(kind)
                accounts[kind] = try await client.read(kind, key: key, now: now)
                accountErrors[kind] = nil
            } catch {
                configured.insert(kind)
                accountErrors[kind] = error.localizedDescription
            }
        }
    }

    /// Gemini 额度的来源由用户选择，nil 表示关闭。换来源时清掉旧数字，避免标错出处。
    public func setGemini(_ source: GeminiSource?) {
        if source != geminiSource { webLimits[.gemini] = nil; webErrors[.gemini] = nil }
        geminiSource = source
    }

    private func readGemini(_ source: GeminiSource, _ now: Date) async throws -> LimitReading {
        switch source {
        case .antigravity: return try AntigravityCLI.readLimits(home: paths.home, now: now)
        case .web:
            guard let geminiWeb else { throw LimitFailure("这里不能使用应用内登录", .chooseSource) }
            do { return try await geminiWeb() } catch is GeminiWebUsage.NotSignedIn { throw LimitFailure("还差一步：登录 Google", .signIn) }
        case .chrome:
            #if canImport(CommonCrypto)
            return try await geminiReader.read(home: paths.home, now: now)
            #else
            throw LimitFailure("这台电脑不支持读取 Chrome", .chooseSource)
            #endif
        }
    }

    private static func failure(_ error: Error) -> LimitFailure { error as? LimitFailure ?? LimitFailure(error.localizedDescription) }

    /// 读取 Grok Build 保存的登录，默认关闭，由用户本人打开。
    public func setGrokApp(enabled: Bool) {
        if grokAppEnabled && !enabled { webLimits[.grok] = nil; webErrors[.grok] = nil }
        grokAppEnabled = enabled
    }

    /// 有 Grok CLI 登录时优先用它；没有或失败时，用户开启了才读 Grok Build。
    private func readGrok(_ now: Date) async throws -> LimitReading? {
        do {
            if let r = try await GrokLimits(home: paths.home, fetch: client.fetch).read(now: now) { return r }
        } catch { if !grokAppEnabled { throw error } }
        guard grokAppEnabled else { return nil }
        let reading = try await SharedPoolLimits(home: paths.home, fetch: poolFetch).read(now: now)
        return grokAppEnabled ? reading : nil
    }

    /// 联网查询 Grok 和 Gemini 的额度。
    public func refreshLimits(now: Date = Date()) async {
        do {
            webLimits[.grok] = try await readGrok(now)
            webErrors[.grok] = nil
        } catch { webErrors[.grok] = Self.failure(error) }
        guard let source = geminiSource else { return }
        do {
            let reading = try await readGemini(source, now)
            if geminiSource == source { webLimits[.gemini] = reading; webErrors[.gemini] = nil }
        } catch { if geminiSource == source { webErrors[.gemini] = Self.failure(error) } }
    }

    private func addWebLimits(to v: inout VendorUsage, missing: SourceStatus) {
        v.limits = webLimits[v.vendor]
        if let e = webErrors[v.vendor] {
            v.statuses.append(.init("订阅额度", e.step == .retry || e.step == .chooseSource ? .error : .needsSetup,
                                  (e.errorDescription ?? "") + (v.limits == nil ? "" : "，显示的是上次的数字"), step: e.step))
        } else if let l = v.limits {
            v.statuses.append(.init("订阅额度", .ok, "来自 \(l.source)"))
        } else { v.statuses.append(missing) }
    }

    public func snapshot(now: Date = Date(), forceLive: Bool = false) -> UsageSnapshot {
        let since = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now))!
        let vendors = [claudeUsage(now, since, forceLive), openaiUsage(now, since, forceLive), geminiUsage(now, since), grokUsage(now, since)]
        return UsageSnapshot(generatedAt: now, vendors: vendors)
    }

    // MARK: 各家

    private func dir(_ p: String) -> URL { paths.home.appendingPathComponent(p, isDirectory: true) }
    private func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

    private func claudeUsage(_ now: Date, _ since: Date, _ force: Bool) -> VendorUsage {
        var v = VendorUsage(vendor: .claude)
        let roots = [dir(".claude/projects"), dir(".config/claude/projects")].filter(exists)
        if roots.isEmpty {
            v.statuses.append(.init("本机日志", .missing, "没有找到 Claude Code 的会话日志"))
        } else {
            let files = roots.flatMap { FileFinder.files(under: $0, since: since) { $0.pathExtension == "jsonl" } }
            Aggregator.apply(claude.scan(files, since: since), to: &v, now: now, calendar: calendar)
            v.statuses.append(logStatus("Claude Code", unreadable: claude.unreadable, extra: "不含网页版和手机版"))
        }
        if useCLIs, force || now.timeIntervalSince(claudeCheckedAt) >= 300 {
            claudeCheckedAt = now
            if let binary = ClaudeCLI.findBinary(home: paths.home) {
                claudeSignedOut = false
                do { claudeLive = try ClaudeCLI.readLimits(binary: binary); claudeError = nil }
                catch is ClaudeCLI.SignedOut { claudeLive = nil; claudeError = nil; claudeSignedOut = true }
                catch { claudeError = error.localizedDescription }
            } else { claudeLive = nil; claudeError = nil; claudeSignedOut = false }
        }
        let line = ClaudeStatusLine(paths: paths)
        v.limits = [claudeLive, line.isInstalled ? line.currentLimits() : nil].compactMap { $0 }.max { $0.observedAt < $1.observedAt }
        if let claudeError { v.statuses.append(.init("订阅额度", .error, claudeError + (v.limits == nil ? "" : "，显示的是上次的数字"), step: .retry)) }
        else if let l = v.limits { v.statuses.append(.init("订阅额度", .ok, "来自 \(l.source)")) }
        else if claudeSignedOut { v.statuses.append(.init("订阅额度", .needsSetup, "还差一步：Claude 桌面版的登录不能共用，需要单独登录一次", step: .signIn)) }
        else { v.statuses.append(.init("订阅额度", .missing, "没有找到 Claude Code，请先安装 Claude 桌面版", step: .install)) }
        addAccount(.anthropicAdmin, to: &v)
        return v
    }

    private func openaiUsage(_ now: Date, _ since: Date, _ force: Bool) -> VendorUsage {
        var v = VendorUsage(vendor: .openai)
        let roots = [dir(".codex/sessions"), dir(".codex/archived_sessions")].filter(exists)
        var logged: LimitReading?
        if roots.isEmpty {
            v.statuses.append(.init("本机日志", .missing, "没有找到 Codex 的会话日志"))
        } else {
            let all = roots.flatMap { FileFinder.files(under: $0, since: since) { $0.pathExtension == "jsonl" || $0.pathExtension == "zst" } }
            let plain = all.filter { $0.url.pathExtension == "jsonl" }
            let names = Set(plain.map(\.url.lastPathComponent))
            let skipped = all.filter { $0.url.pathExtension == "zst" && !names.contains($0.url.deletingPathExtension().lastPathComponent) }.count
            Aggregator.apply(codex.scan(plain, since: since), to: &v, now: now, calendar: calendar)
            logged = codex.entries.values.compactMap(\.parser.limits).max { $0.observedAt < $1.observedAt }
            v.statuses.append(logStatus("Codex", unreadable: codex.unreadable,
                                        extra: skipped > 0 ? "有 \(skipped) 个压缩日志未计入，数字偏低" : "不含 ChatGPT 网页版"))
        }
        if useCLIs, force || now.timeIntervalSince(codexCheckedAt) >= 300 {
            codexCheckedAt = now
            if let binary = CodexAppServer.findBinary(home: paths.home) {
                codexSignedOut = false
                do { codexLive = try CodexAppServer.readLimits(binary: binary); codexError = nil }
                catch CodexAppServer.Failure.signedOut { codexLive = nil; codexError = nil; codexSignedOut = true }
                catch { codexError = error.localizedDescription }
            } else { codexLive = nil; codexError = nil; codexSignedOut = false }
        }
        v.limits = [codexLive, logged].compactMap { $0 }.max { $0.observedAt < $1.observedAt }
        if let codexError { v.statuses.append(.init("订阅额度", .error, codexError + (v.limits == nil ? "" : "，显示的是上次的数字"), step: .retry)) }
        else if codexSignedOut { v.statuses.append(.init("订阅额度", .needsSetup, "还差一步：登录 Codex", step: .signIn)) }
        else if let l = v.limits { v.statuses.append(.init("订阅额度", .ok, "来自 \(l.source)")) }
        else { v.statuses.append(.init("订阅额度", .missing, "没有找到 Codex，请先安装 ChatGPT 桌面版", step: .install)) }
        addAccount(.openaiAdmin, to: &v)
        return v
    }

    private func geminiUsage(_ now: Date, _ since: Date) -> VendorUsage {
        var v = VendorUsage(vendor: .gemini)
        let root = dir(".gemini/tmp")
        let files = exists(root) ? FileFinder.files(under: root, since: since) {
            $0.lastPathComponent.hasPrefix("session-") && ["json", "jsonl"].contains($0.pathExtension)
        } : []
        if files.isEmpty {
            v.statuses.append(.init("本机日志", .missing, "最近 7 天没有 Gemini CLI 会话"))
        } else {
            let live = Set(files.map(\.url.path))
            geminiCache = geminiCache.filter { live.contains($0.key) }
            for f in files {
                if let c = geminiCache[f.url.path], c.size == f.size, c.modified == f.modified { continue }
                guard let data = try? Data(contentsOf: f.url) else { continue }
                geminiCache[f.url.path] = (f.size, f.modified, GeminiParser.records(data, file: f.url.path))
            }
            let records = geminiCache.values.flatMap(\.records).filter { $0.date >= since }
            Aggregator.apply(records, to: &v, now: now, calendar: calendar)
            v.statuses.append(logStatus("Gemini CLI", unreadable: files.count - geminiCache.count, extra: "不含网页版"))
        }
        addWebLimits(to: &v, missing: geminiSource != nil
            ? .init("订阅额度", .missing, "正在查询")
            : .init("订阅额度", .needsSetup, "还差一步：选择从哪里读取 Gemini 额度", step: .chooseSource))
        return v
    }

    private func grokUsage(_ now: Date, _ since: Date) -> VendorUsage {
        var v = VendorUsage(vendor: .grok)
        let root = dir(".grok/sessions")
        if exists(root) {
            let files = FileFinder.files(under: root, since: since) { $0.lastPathComponent == "updates.jsonl" }
            let records = grok.scan(files, since: since)
            let undated = grok.entries.values.map(\.parser.undated).reduce(0, +)
            if records.isEmpty && undated > 0 {
                v.statuses.append(.init("本机日志", .unavailable, "日志里的记录没有时间，无法按天统计"))
            } else {
                Aggregator.apply(records, to: &v, now: now, calendar: calendar)
                v.statuses.append(logStatus("Grok CLI", unreadable: grok.unreadable,
                                            extra: undated > 0 ? "有 \(undated) 条记录没有时间，未计入" : "不含网页版和 X"))
            }
        } else {
            v.statuses.append(.init("本机日志", .missing, "没有找到 Grok CLI 的会话日志"))
        }
        addWebLimits(to: &v, missing: grokAppEnabled
            ? .init("订阅额度", .missing, "正在查询")
            : GrokLimits.findBinary(home: paths.home) == nil
            ? .init("订阅额度", .needsSetup, "还差一步：安装 Grok 官方命令行工具", step: .install)
            : .init("订阅额度", .needsSetup, "还差一步：登录 Grok", step: .signIn))
        addAccount(.xaiManagement, to: &v)
        return v
    }

    private func logStatus(_ tool: String, unreadable: Int, extra: String) -> SourceStatus {
        unreadable > 0
            ? .init("本机日志", .error, "\(tool) 有 \(unreadable) 个日志读取失败，数字偏低")
            : .init("本机日志", .ok, "\(tool) 在这台电脑上的用量，\(extra)")
    }

    private func addAccount(_ kind: AccountKind, to v: inout VendorUsage) {
        v.account = accounts[kind]
        if let e = accountErrors[kind] {
            v.statuses.append(.init("API 账单", .error, e + (v.account == nil ? "" : "，显示的是上次的数字")))
        } else if v.account != nil {
            v.statuses.append(.init("API 账单", .ok, "本月数据，按 UTC 计算"))
        } else if configured.contains(kind) {
            v.statuses.append(.init("API 账单", .missing, "正在查询"))
        }
    }
}
