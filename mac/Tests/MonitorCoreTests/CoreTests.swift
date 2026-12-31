import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MonitorCore

final class CoreTests: XCTestCase {
    var home: URL!
    let now = ISO8601DateFormatter().date(from: "2026-12-27T12:00:00Z")!
    var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    func write(_ path: String, _ text: String, append: Bool = false) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = append ? (try? String(contentsOf: url, encoding: .utf8)) ?? "" : ""
        try (old + text).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
    }
    func engine() -> UsageEngine { UsageEngine(paths: Paths(home: home), calendar: calendar, useCLIs: false) }
    func usage(_ v: Vendor, _ s: UsageSnapshot) -> VendorUsage { s.vendors.first { $0.vendor == v }! }

    func claudeLine(_ id: String, _ time: String, output: Int) -> String {
        #"{"type":"assistant","timestamp":"\#(time)","requestId":"r","message":{"id":"\#(id)","model":"m","usage":{"input_tokens":10,"cache_read_input_tokens":100,"cache_creation_input_tokens":5,"output_tokens":\#(output)}}}"# + "\n"
    }

    func testClaudeDedupesAndReadsAppendedLines() async throws {
        let e = engine(), path = ".claude/projects/p/a.jsonl"
        try write(path, claudeLine("1", "2026-12-27T10:00:00.123Z", output: 1) + claudeLine("1", "2026-12-27T10:00:01Z", output: 20)
            + claudeLine("2", "2026-12-26T10:00:00Z", output: 5) + claudeLine("old", "2026-12-01T10:00:00Z", output: 999))
        var c = usage(.claude, await e.snapshot(now: now))
        XCTAssertEqual(c.today, TokenCount(input: 10, cacheRead: 100, cacheWrite: 5, output: 20))
        XCTAssertEqual(c.last7Days?.total, 135 + 120)

        // 写了一半的行这次不算，补完后只算一次。
        let line = claudeLine("3", "2026-12-27T11:00:00Z", output: 7)
        try write(path, String(line.prefix(60)), append: true)
        c = usage(.claude, await e.snapshot(now: now))
        XCTAssertEqual(c.today?.output, 20)
        try write(path, String(line.dropFirst(60)), append: true)
        c = usage(.claude, await e.snapshot(now: now))
        XCTAssertEqual(c.today?.output, 27)
    }

    func testCodexCountsLastUsageOnceAndReadsLimits() async throws {
        func line(_ t: String, total: Int, last: Int, used: Int) -> String {
            #"{"timestamp":"\#(t)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(total),"cached_input_tokens":0,"output_tokens":1,"total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(last),"cached_input_tokens":40,"output_tokens":1,"total_tokens":\#(last)}},"rate_limits":{"primary":{"used_percent":\#(used),"window_minutes":300,"resets_at":1798380000},"secondary":null}}}"# + "\n"
        }
        let ctx = #"{"timestamp":"2026-12-27T09:00:00Z","type":"turn_context","payload":{"model":"gpt-x"}}"# + "\n"
        let a = ctx + line("2026-12-27T09:00:01Z", total: 100, last: 100, used: 3)
        try write(".codex/sessions/2026/12/27/a.jsonl", a + line("2026-12-27T09:00:02Z", total: 100, last: 100, used: 3) + line("2026-12-27T09:01:00Z", total: 300, last: 200, used: 8))
        try write(".codex/sessions/2026/12/27/fork.jsonl", a)
        let o = usage(.openai, await engine().snapshot(now: now))
        XCTAssertEqual(o.today, TokenCount(input: 60 + 160, cacheRead: 80, output: 2))
        XCTAssertEqual(o.models, [ModelUsage(model: "gpt-x", tokens: 302)])
        XCTAssertEqual(o.limits?.windows.first?.usedPercent, 8)
        XCTAssertEqual(o.limits?.windows.first?.label, "5 小时")
    }

    func testGeminiBothFormatsAndGrok() async throws {
        let m = #"{"id":"1","type":"gemini","timestamp":"2026-12-27T08:00:00.000Z","model":"g","tokens":{"input":100,"output":5,"cached":80,"thoughts":3,"tool":2,"total":110}}"#
        try write(".gemini/tmp/x/chats/session-a.json", #"{"sessionId":"s","messages":[\#(m)]}"#)
        try write(".gemini/tmp/x/chats/session-b.jsonl", #"{"sessionId":"t"}"# + "\n" + m + "\n")
        try write(".grok/sessions/x/y/updates.jsonl", #"{"timestamp":1798358400,"params":{"update":{"sessionUpdate":"turn_completed","prompt_id":"p","usage":{"inputTokens":50,"outputTokens":4,"cachedReadTokens":30}}}}"# + "\n")
        let s = await engine().snapshot(now: now)
        XCTAssertEqual(usage(.gemini, s).today, TokenCount(input: 44, cacheRead: 160, output: 16))
        XCTAssertEqual(usage(.grok, s).today, TokenCount(input: 20, cacheRead: 30, output: 4))
    }

    func testNoDataIsNotZero() async {
        for v in await engine().snapshot(now: now).vendors { XCTAssertNil(v.today); XCTAssertFalse(v.hasData) }
    }

    func testClaudeLimitMergeAndExpiry() throws {
        func json(_ used: Double, _ reset: Double) -> Data { Data(#"{"cwd":null,"rate_limits":{"five_hour":{"used_percentage":\#(used),"resets_at":\#(reset)}}}"#.utf8) }
        let t = now.timeIntervalSince1970 + 3600
        let a = ClaudeStatusLine.parse(json(40, t), observedAt: now)!
        let idle = ClaudeStatusLine.parse(json(12, t), observedAt: now)!
        let next = ClaudeStatusLine.parse(json(2, t + 18000), observedAt: now)!
        XCTAssertEqual(ClaudeStatusLine.merge(old: a, new: idle).windows[0].usedPercent, 40)
        XCTAssertEqual(ClaudeStatusLine.merge(old: a, new: next).windows[0].usedPercent, 2)
        XCTAssertEqual(ClaudeStatusLine.merge(old: next, new: a).windows[0].usedPercent, 2)
        XCTAssertTrue(a.windows[0].isExpired(at: now.addingTimeInterval(7200)))
    }

    func testStatusLineInstallChainsAndRestores() throws {
        try write(".claude/settings.json", #"{"model":"opus","statusLine":{"type":"command","command":"printf 'it'\\''s '; cat | wc -c","padding":1}}"#)
        let line = ClaudeStatusLine(paths: Paths(home: home))
        let before = try JSONSerialization.jsonObject(with: Data(contentsOf: line.settings)) as! NSDictionary
        try line.install(); try line.install()
        XCTAssertTrue(line.isInstalled)

        let p = Process(), input = Pipe(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", line.command]
        p.standardInput = input; p.standardOutput = out
        try p.run()
        input.fileHandleForWriting.write(Data(#"{"rate_limits":{"five_hour":{"used_percentage":9,"resets_at":1}}}"#.utf8))
        try input.fileHandleForWriting.close()
        p.waitUntilExit()
        XCTAssertTrue(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).hasPrefix("it's "))
        XCTAssertEqual(line.currentLimits()?.windows.first?.usedPercent, 9)

        try line.uninstall()
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: line.settings)) as! NSDictionary, before)
    }

    func testBrokenClaudeSettingsAreLeftAlone() throws {
        try write(".claude/settings.json", "{ broken")
        XCTAssertThrowsError(try ClaudeStatusLine(paths: Paths(home: home)).install())
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent(".claude/settings.json"), encoding: .utf8), "{ broken")
    }

    func testAccountResponses() async throws {
        let client = AccountClient { r in
            let u = r.url!.absoluteString
            let body: String
            if u.contains("analytics/cost") { body = #"{"data":[{"cost":{"amount":"41280.000000"}}],"data_refreshed_at":"2026-12-27T01:00:00Z"}"# }
            else if u.contains("analytics/usage") { body = #"{"data":[{"usage":{"total_tokens":77}}]}"# }
            else if u.contains("organization/costs") {
                body = u.contains("page=n") ? #"{"data":[{"results":[{"amount":{"value":"0.5"}}]}],"has_more":false}"#
                    : #"{"data":[{"results":[{"amount":{"value":1.25}}]}],"has_more":true,"next_page":"n"}"#
            } else if u.contains("usage/completions") { body = #"{"data":[{"results":[{"input_tokens":3,"output_tokens":4}]}],"has_more":false}"# }
            else if u.contains("validation") { body = #"{"scope":"SCOPE_TEAM","scopeId":"team-1"}"# }
            else if u.contains("team-1/prepaid") { body = #"{"total":{"val":"-1000"}}"# }
            else if u.contains("team-1/usage") { body = #"{"timeSeries":[{"dataPoints":[{"values":[0.5]},{"values":[2]}]}]}"# }
            else { return (Data(), 404) }
            return (Data(body.utf8), 200)
        }
        let a = try await client.read(.anthropicAdmin, key: "k", now: now)
        XCTAssertEqual(a.monthCostUSD, 412.8); XCTAssertEqual(a.monthTokens, 77)
        let o = try await client.read(.openaiAdmin, key: "k", now: now)
        XCTAssertEqual(o.monthCostUSD, 1.75); XCTAssertEqual(o.monthTokens, 7)
        let x = try await client.read(.xaiManagement, key: "k", now: now)
        XCTAssertEqual(x.monthCostUSD, 2.5); XCTAssertEqual(x.balanceUSD, 10)
    }

    func testAccountErrorIsReported() async {
        struct Keys: CredentialStore { func secret(for kind: AccountKind) -> String? { kind == .openaiAdmin ? "k" : nil } }
        let e = UsageEngine(paths: Paths(home: home), client: AccountClient { _ in (Data(), 401) }, credentials: Keys(), useCLIs: false)
        await e.refreshAccounts(now: now)
        let status = usage(.openai, await e.snapshot(now: now)).statuses.first { $0.name == "API 账单" }
        XCTAssertEqual(status?.state, .error)
    }

    func testCodexServerParse() {
        let r: [String: Any] = ["rateLimitsByLimitId": ["codex": ["primary": ["usedPercent": 25, "windowDurationMins": 10080, "resetsAt": 1798380000]]]]
        XCTAssertEqual(CodexAppServer.parse(r, at: now)?.windows.first?.label, "7 天")
    }

    func testGrokWeeklyLimit() async throws {
        func grpc(_ config: [UInt8]) -> Data {
            let m = [0x0a, UInt8(config.count)] + config
            return Data([0, 0, 0, 0, UInt8(m.count)] + m)
        }
        var end = UInt64(now.timeIntervalSince1970) + 1000, varint: [UInt8] = []
        while end >= 0x80 { varint.append(UInt8(end & 0x7f) | 0x80); end >>= 7 }
        varint.append(UInt8(end))
        let ts = [0x2a, UInt8(varint.count + 1), 0x08] + varint
        let used = [0x0d] + withUnsafeBytes(of: Float(37.5).bitPattern.littleEndian, Array.init) + ts
        try write(".grok/auth.json", #"{"https://auth.x.ai::c":{"key":"tok"}}"#)
        let now = self.now
        func read(_ body: Data) async throws -> LimitWindow? {
            try await GrokLimits(home: home, fetch: { r in
                XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer tok"); return (body, 200)
            }).read(now: now)?.windows.first
        }
        let w = try await read(grpc(used))
        XCTAssertEqual(w, LimitWindow(minutes: 10080, usedPercent: 37.5, resetsAt: Date(timeIntervalSince1970: now.timeIntervalSince1970 + 1000)))
        let zero = try await read(grpc(ts))
        XCTAssertEqual(zero?.usedPercent, 0)
        do { _ = try await read(Data()); XCTFail("登录失效应当报错") } catch {}
    }

    func testGeminiUsageParse() throws {
        let inner = "[2,[[null,0.23,1,[1798390000,0]],[null,0.5,2,[1798900000]]]]"
        let row = try JSONSerialization.data(withJSONObject: [["wrb.fr", "jSf9Qc", inner]])
        let body = Data(")]}'\n\n123\n".utf8) + row + Data("\n".utf8)
        let w = try GeminiUsageParser.parse(body, at: now).windows
        XCTAssertEqual(w.map(\.minutes), [300, 10080])
        XCTAssertEqual(w.map { Int($0.usedPercent.rounded()) }, [23, 50])
        XCTAssertEqual(w[0].resetsAt, Date(timeIntervalSince1970: 1798390000))
    }

    func testClaudeUsageText() {
        let text = "You are using your subscription\n\nCurrent session: 23% used · resets Dec 27, 5:11pm (UTC)\nCurrent week (all models): 41% used · resets Jan 2, 6pm (UTC)\nCurrent week (Sonnet only): 3% used"
        let w = ClaudeCLI.parse(text, at: now)!.windows
        XCTAssertEqual(w.map(\.usedPercent), [23, 41])
        XCTAssertEqual(w[0].resetsAt, ISO8601DateFormatter().date(from: "2026-12-27T17:11:00Z"))
        XCTAssertEqual(w[1].resetsAt, ISO8601DateFormatter().date(from: "2027-01-02T18:00:00Z"))
    }

    /// 2.1.358 未登录时的真实输出：命令成功，但只有本次会话的统计，不能当成 0%。
    func testClaudeUsageTextWhenSignedOut() {
        let text = "Estimated cost:        $0.0000\nTotal duration (API):  0s\nTotal duration (wall): 0s\nTotal code changes:    0 lines added, 0 lines removed\nUsage:                 0 input, 0 output, 0 cache read, 0 cache write"
        XCTAssertNil(ClaudeCLI.parse(text, at: now))
    }

    func testFindsBundledClaudeInHashedFolder() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("Library/Application Support/Claude/claude-code")
        for version in ["2.1.99/aaa", "2.1.358/bbb"] {
            let dir = root.appendingPathComponent("\(version)/claude.app/Contents/MacOS")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: dir.appendingPathComponent("claude").path, contents: Data(), attributes: [.posixPermissions: 0o755])
        }
        // 装了独立命令行版的电脑会优先用它，这里只检查桌面版路径。
        let found = try XCTUnwrap(ClaudeCLI.findBinary(home: home)).path
        if !found.hasPrefix("/opt") && !found.hasPrefix("/usr") { XCTAssertTrue(found.contains("2.1.358/bbb")) }
    }

    func testSharedPoolCookieEncodesUser() {
        let payload = Data(#"{"sub":"x|a+b@c"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(SharedPoolLimits.cookie("h.\(payload).s"), "WorkosCursorSessionToken=a%2Bb%40c%3A%3Ah.\(payload).s")
        XCTAssertEqual(SharedPoolLimits.shape("a|b"), "1 段，含其他字符")
    }

    /// 新版 Grok Build 的加密登录要说明原因，并且不能发出请求。
    func testSharedPoolEncryptedLogin() async throws {
        func db(_ sql: String) throws {
            let url = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3"); p.arguments = [url.path, sql]
            try p.run(); p.waitUntilExit()
        }
        func failure() async -> String {
            do {
                _ = try await SharedPoolLimits(home: home, fetch: { _ in XCTFail("不应联网"); return (Data(), 200) }).read(now: now)
                return ""
            } catch { return error.localizedDescription }
        }
        try db("CREATE TABLE ItemTable(key TEXT, value BLOB)")
        var m = await failure(); XCTAssertTrue(m.contains("没有登录信息"), m)
        try db("INSERT INTO ItemTable VALUES('cursorAuth/accessToken','cursor-safe-storage:v1:c2VjcmV0')")
        m = await failure(); XCTAssertTrue(m.contains("加密"), m); XCTAssertFalse(m.contains("c2VjcmV0"))
    }

    /// Claude Code 2.1.358 登录订阅账号后的格式，数字是编造的。
    func testClaudeUsageRealFormat() {
        let text = "Current session: 25% used · 1h 16m of 5h · resets Dec 27 at 8:30am (America/New_York)\nCurrent week (all models): 40% used · day 3 of 7 · resets Dec 31 at 11am (America/New_York)\n  59%  Start fresh when you switch tasks"
        let w = ClaudeCLI.parse(text, at: now)!.windows, iso = ISO8601DateFormatter()
        XCTAssertEqual(w.map(\.remainingPercent), [75, 60])
        XCTAssertEqual(w.map(\.resetsAt), [iso.date(from: "2026-12-27T13:30:00Z"), iso.date(from: "2026-12-31T16:00:00Z")])
    }

    func testChromeBlockedIsNotMissing() {
        let blocked = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        XCTAssertTrue(ChromeAccess.isBlocked(blocked))
        XCTAssertFalse(ChromeAccess.isBlocked(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)))
        XCTAssertEqual(ChromeAccess.check(home: home), .notInstalled)
    }

    /// agy 1.6.4 的返回格式，数字是编造的。
    func testAntigravityUsage() {
        func body(_ gemini: String) -> Data { Data(#"{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[\#(gemini)]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":0.1},{"id":"3p-5h","window":"5h","remaining_fraction":0.2}]}]}}}"#.utf8) }
        let weekly = #"{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.996,"reset_time":"2027-01-02T08:00:00Z"}"#
        let session = #"{"id":"gemini-5h","window":"5h","remaining_fraction":1,"reset_time":"2026-12-27T15:00:00Z"}"#
        let both = AntigravityCLI.parse(body(weekly + "," + session), at: now)!
        XCTAssertEqual(both.windows.map(\.minutes), [300, 10080])
        XCTAssertEqual(both.windows.map { Int($0.remainingPercent.rounded()) }, [100, 100]) // 不是 Claude/GPT 组的 10%、20%
        XCTAssertEqual(both.windows[1].resetsAt, ISO8601DateFormatter().date(from: "2027-01-02T08:00:00Z"))
        XCTAssertEqual(both.source, "Antigravity")
        XCTAssertEqual(AntigravityCLI.parse(body(weekly), at: now)?.windows.map(\.minutes), [10080]) // 只有每周
        let idle = #"{"id":"gemini-5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},{"id":"gemini-weekly","disabled":true,"remaining_fraction":1}"#
        XCTAssertEqual(AntigravityCLI.parse(body(idle), at: now)?.windows, [LimitWindow(minutes: 300, usedPercent: 0, resetsAt: nil)])
        XCTAssertNil(AntigravityCLI.parse(body(#"{"id":"gemini-5h"}"#), at: now)) // 没有数字不是 0
        XCTAssertNil(AntigravityCLI.parse(Data(#"{"status":"ERROR"}"#.utf8), at: now))
    }

    /// 用假的 agy 走完整流程：没装、没登录、正常。
    func testAntigravitySteps() async throws {
        let e = engine()
        await e.setGemini(.antigravity)
        func status() async -> SourceStatus? {
            await e.refreshLimits(now: now)
            return usage(.gemini, await e.snapshot(now: now)).statuses.first { $0.name == "订阅额度" }
        }
        func agy(_ script: String) throws {
            try write(".local/bin/agy", "#!/bin/sh\n" + script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path + "/.local/bin/agy")
        }
        if AntigravityCLI.findBinary(home: home) == nil { let s = await status(); XCTAssertEqual(s?.step, .install) }
        try agy(#"echo "Error: authentication required. Run 'agy' to log in, then retry." >&2; echo '{"status":"ERROR"}'; exit 1"#)
        var snap: UsageSnapshot
        var s = await status(); XCTAssertEqual(s?.step, .signIn); XCTAssertEqual(s?.state, .needsSetup)
        try agy(#"[ "$*" = "--log-file /dev/null usage --json" ] && echo '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-5h","remaining_fraction":0.4}]}]}}}'"#)
        s = await status(); XCTAssertEqual(s?.state, .ok); XCTAssertNil(s?.step)
        snap = await e.snapshot(now: now); XCTAssertEqual(usage(.gemini, snap).limits?.windows.first?.remainingPercent ?? 0, 40, accuracy: 0.001)
        // 换来源后不能留着旧来源的数字。
        await e.setGemini(.chrome)
        snap = await e.snapshot(now: now); XCTAssertNil(usage(.gemini, snap).limits)
        await e.setGemini(nil)
        snap = await e.snapshot(now: now); XCTAssertEqual(usage(.gemini, snap).statuses.last?.step, .chooseSource)
    }

    func testGeminiWebFlow() async throws {
        let inner = "[2,[[null,0.23,1,[1798390000,0]]]]"
        let row = String(decoding: try JSONSerialization.data(withJSONObject: [["wrb.fr", "jSf9Qc", inner]]), as: UTF8.self)
        var posts: [String] = []
        let r = try await GeminiWebUsage.read(now: now) { path, _, form in
            guard let form else { return .init(status: 200, text: #"{"cfb2h":"build_1","FdrFJe":"-12"}"#, path: path) }
            XCTAssertTrue(path.contains("bl=build_1") && path.contains("f.sid=-12"), path)
            posts.append(form)
            return posts.count == 1 ? .init(status: 400, text: #"[["xsrf","tok:1"]]"#, path: path) : .init(status: 200, text: ")]}'\n\n" + row + "\n", path: path)
        }
        XCTAssertEqual(r.windows.map { Int($0.remainingPercent) }, [77])
        XCTAssertEqual(posts.count, 2); XCTAssertTrue(posts[1].hasSuffix("&at=tok%3A1"))
        do { // 没登录会被带到 /app
            _ = try await GeminiWebUsage.read(now: now) { _, _, _ in .init(status: 200, text: "", path: "/app") }
            XCTFail("应当提示登录")
        } catch is GeminiWebUsage.NotSignedIn {}
        let e = UsageEngine(paths: Paths(home: home), calendar: calendar, useCLIs: false, geminiWeb: { throw GeminiWebUsage.NotSignedIn() })
        await e.setGemini(.web); await e.refreshLimits(now: now)
        let snap = await e.snapshot(now: now); XCTAssertEqual(usage(.gemini, snap).statuses.last?.step, .signIn)
    }

    func testLoginWindowStaysOnGoogle() {
        for ok in ["https://accounts.google.com/x", "https://gemini.google.com/usage", "https://accounts.youtube.com/a", "https://accounts.google.ca/a", "https://accounts.google.co.jp/a"] {
            XCTAssertTrue(GeminiWebUsage.isGoogle(URL(string: ok)), ok)
        }
        for bad in ["http://accounts.google.com", "https://google.com.evil.com", "https://evilgoogle.com", "https://accounts.google.evil.com", "https://youtube.com"] {
            XCTAssertFalse(GeminiWebUsage.isGoogle(URL(string: bad)), bad)
        }
    }

    func testLoginScriptQuotesPath() {
        let s = ClaudeCLI.loginScript(binary: URL(fileURLWithPath: "/a b/it's/claude"))
        XCTAssertTrue(s.contains(#"'/a b/it'\''s/claude' auth login"#), s)
    }

    func testRemaining() {
        XCTAssertEqual(LimitWindow(minutes: 300, usedPercent: 12, resetsAt: nil).remainingText(at: now), "剩余 88%")
        XCTAssertEqual(LimitWindow(minutes: 300, usedPercent: 130, resetsAt: nil).remainingText(at: now), "剩余 0%")
        XCTAssertNil(LimitWindow(minutes: 300, usedPercent: 80, resetsAt: now).remainingText(at: now)) // 已重置不能显示 100%
    }

    func testSharedPoolParse() {
        func parse(_ plan: [String: Any], _ start: String, _ end: String) -> LimitWindow? {
            SharedPoolLimits.parse(["billingCycleStart": start, "billingCycleEnd": end, "individualUsage": ["plan": plan]], at: now)?.windows.first
        }
        let iso = ISO8601DateFormatter()
        let monthly = parse(["totalPercentUsed": 37.5], "2026-12-15T00:00:00.000Z", "2027-01-15T00:00:00.000Z")
        XCTAssertEqual(monthly?.remainingPercent, 62.5)
        XCTAssertEqual(monthly?.resetsAt, iso.date(from: "2026-12-29T00:00:00Z"))
        XCTAssertEqual(monthly?.resetIsEstimated, true)
        let weekly = parse(["totalPercentUsed": 10], "2026-12-24T00:00:00Z", "2026-12-31T00:00:00Z")
        XCTAssertEqual(weekly?.resetsAt, iso.date(from: "2026-12-31T00:00:00Z"))
        XCTAssertNil(weekly?.resetIsEstimated)
        XCTAssertNil(parse([:], "2026-12-15T00:00:00Z", "2027-01-15T00:00:00Z")) // 没有数字不是 0
    }

    func testSharedPoolStaysOnCursor() {
        XCTAssertTrue(SharedPoolLimits.mayFollow(URL(string: "https://www.cursor.com/api")))
        for bad in ["http://cursor.com", "https://evilcursor.com", "https://cursor.com.evil.com", "https://authenticator.cursor.sh"] {
            XCTAssertFalse(SharedPoolLimits.mayFollow(URL(string: bad)), bad)
        }
        XCTAssertNil(SharedPoolLimits.cookie("a.b.c\r\nX: 1"))
    }

    /// 用假数据库和假令牌走完整流程：默认不读，开启后才查询，关闭后清掉。
    func testSharedPoolIsOptIn() async throws {
        let payload = Data(#"{"sub":"auth0|user_1"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let token = "h.\(payload).s"
        let db = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.standardOutput = FileHandle.nullDevice
        p.arguments = [db.path, "PRAGMA journal_mode=WAL; CREATE TABLE ItemTable(key TEXT, value BLOB); INSERT INTO ItemTable VALUES('cursorAuth/accessToken','\(token)');"]
        try p.run(); p.waitUntilExit()
        let before = try Data(contentsOf: db)

        let calls = Counter()
        let e = UsageEngine(paths: Paths(home: home), calendar: calendar, useCLIs: false, poolFetch: { r in
            calls.add()
            XCTAssertEqual(r.url?.host, "cursor.com")
            XCTAssertEqual(r.value(forHTTPHeaderField: "Cookie"), "WorkosCursorSessionToken=user_1%3A%3A\(token)")
            return (Data(#"{"individualUsage":{"plan":{"totalPercentUsed":25}}}"#.utf8), 200)
        })
        await e.refreshLimits(now: now)
        var g = usage(.grok, await e.snapshot(now: now))
        XCTAssertEqual(calls.value, 0); XCTAssertNil(g.limits)
        XCTAssertEqual(g.statuses.first { $0.name == "订阅额度" }?.state, .needsSetup)
        await e.setGrokApp(enabled: true)
        await e.refreshLimits(now: now)
        g = usage(.grok, await e.snapshot(now: now))
        XCTAssertEqual(g.limits?.windows.first?.remainingPercent, 75)
        await e.setGrokApp(enabled: false)
        g = usage(.grok, await e.snapshot(now: now))
        XCTAssertNil(g.limits)
        XCTAssertEqual(try Data(contentsOf: db), before)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
