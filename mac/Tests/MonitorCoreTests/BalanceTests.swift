import XCTest
@testable import MonitorCore

/// 全部用官方文档里的示例或编造的数据，不联网，不用真实密钥。
final class BalanceTests: XCTestCase {
    let now = ISO8601DateFormatter().date(from: "2026-12-27T12:00:00Z")!
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    func config(_ kind: ProviderKind, _ change: (inout ProviderConfig) -> Void = { _ in }) -> ProviderConfig {
        var c = ProviderConfig(kind: kind, name: "x"); change(&c); return c
    }
    /// 返回结果和实际请求。
    func read(_ c: ProviderConfig, _ body: String, status: Int = 200, secret: ProviderSecret = .init(key: "sk-test")) async throws -> BalanceReading {
        try await BalanceClient { r in
            XCTAssertEqual(r.url?.scheme, "https"); XCTAssertEqual(r.url?.host, c.host)
            XCTAssertFalse(r.url!.absoluteString.contains(secret.key)) // 密钥不能进地址
            return (Data(body.utf8), status)
        }.read(c, secret, now: now)
    }
    func failure(_ c: ProviderConfig, _ body: String, status: Int = 200, secret: ProviderSecret = .init(key: "sk-test")) async -> BalanceFailure? {
        do { _ = try await read(c, body, status: status, secret: secret); return nil } catch { return error as? BalanceFailure }
    }

    func testDeepSeek() async throws {
        let r = try await read(config(.deepseek), #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"0.00"},{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}]}"#)
        XCTAssertEqual(r.amounts, [Money(currency: "CNY", remaining: 110)]); XCTAssertFalse(r.isBlocked)
        let two = try await read(config(.deepseek), #"{"is_available":false,"balance_infos":[{"currency":"CNY","total_balance":"1"},{"currency":"USD","total_balance":"2"}]}"#)
        XCTAssertEqual(two.amounts.count, 2) // 不同币种分开，不相加
        XCTAssertEqual(ProviderBalance(config: config(.deepseek), reading: two).level, .empty)
        let f = await failure(config(.deepseek), "{}"); XCTAssertNotNil(f)
    }

    func testKimiRegions() async throws {
        let body = #"{"code":0,"data":{"available_balance":49.58894,"voucher_balance":46.58893,"cash_balance":3.00001},"scode":"0x0","status":true}"#
        let cn = try await read(config(.kimi), body); XCTAssertEqual(cn.main, Money(currency: "CNY", remaining: 49.58894))
        let global = config(.kimi) { $0.region = .global }
        XCTAssertEqual(global.host, "api.moonshot.ai")
        let us = try await read(global, body); XCTAssertEqual(us.main?.currency, "USD")
        let f = await failure(config(.kimi), #"{"code":5,"message":"bad sk-test"}"#)
        XCTAssertNotNil(f); XCTAssertFalse(f!.localizedDescription.contains("sk-test")) // 不带接口原文
    }

    func testSiliconFlowUsesChosenCurrency() async throws {
        let r = try await read(config(.siliconflow) { $0.currency = "USD" }, #"{"code":20000,"status":true,"data":{"balance":"0.88","chargeBalance":"88.00","totalBalance":"88.88"}}"#)
        XCTAssertEqual(r.main, Money(currency: "USD", remaining: 88.88))
    }

    func testOpenRouter() async throws {
        let limited = try await read(config(.openrouter), #"{"data":{"limit":100,"limit_remaining":74.5,"usage":25.5,"usage_daily":1.5,"usage_weekly":9,"usage_monthly":25.5,"is_management_key":false}}"#)
        XCTAssertEqual(limited.main, Money(currency: "USD", remaining: 74.5, used: 25.5, total: 100))
        XCTAssertEqual(limited.spend.first, .init("今天花费", 1.5))
        XCTAssertEqual(ProviderBalance(config: config(.openrouter), reading: limited).fraction, 0.745)
        let open = try await read(config(.openrouter), #"{"data":{"limit":null,"limit_remaining":null,"usage":3,"usage_daily":0}}"#)
        XCTAssertTrue(open.isUnlimited)
        XCTAssertEqual(ProviderBalance(config: config(.openrouter), reading: open).amountText, "无上限")
        let f = await failure(config(.openrouter), #"{"data":{"label":"x"}}"#); XCTAssertNotNil(f) // 字段缺失不等于无上限

        let client = BalanceClient { r in
            (Data((r.url!.path.hasSuffix("credits") ? #"{"data":{"total_credits":100.5,"total_usage":25.75}}"# : #"{"data":{"is_management_key":true,"limit":null}}"#).utf8), 200)
        }
        let credits = try await client.read(config(.openrouter), .init(key: "k"), now: now)
        XCTAssertEqual(credits.main, Money(currency: "USD", remaining: 74.75))
    }

    func testAliyunBalanceAndErrors() async throws {
        let s = ProviderSecret(key: "SECRETVALUE", keyID: "LTAIEXAMPLE")
        let r = try await read(config(.aliyun), #"{"Code":"200","Success":true,"Data":{"AvailableAmount":"10,000.50","Currency":"CNY"}}"#, secret: s)
        XCTAssertEqual(r.main, Money(currency: "CNY", remaining: 10000.5))
        for (code, text) in [("InvalidAccessKeyId.NotFound", "ID"), ("SignatureDoesNotMatch", "Secret"), ("NoPermission", "权限")] {
            let f = await failure(config(.aliyun), #"{"Code":"\#(code)","Message":"LTAIEXAMPLE bad"}"#, status: 403, secret: s)
            XCTAssertEqual(f?.needsKey, true, code); XCTAssertTrue(f!.localizedDescription.contains(text), code)
            XCTAssertFalse(f!.localizedDescription.contains("LTAIEXAMPLE"))
        }
        let missing = await failure(config(.aliyun), "{}"); XCTAssertEqual(missing?.needsKey, true)
        XCTAssertEqual(config(.aliyun) { $0.region = .global }.host, "business.ap-southeast-1.aliyuncs.com")
    }

    /// 阿里云官方文档给出的签名示例。
    func testAliyunSignatureVector() {
        let (r, hash) = AliyunSigner.request(host: "ecs.cn-shanghai.aliyuncs.com", action: "RunInstances", version: "2014-05-26",
            query: ["ImageId": "win2019_1809_x64_dtc_zh-cn_40G_alibase_20230811.vhd", "RegionId": "cn-shanghai"],
            keyID: "YourAccessKeyId", secret: "YourAccessKeySecret", nonce: "3156853299f313e23d1673dc12e1703d",
            date: ISO8601DateFormatter().date(from: "2023-10-26T10:22:32Z")!)
        XCTAssertEqual(hash, "7ea06492da5221eba5297e897ce16e55f964061054b7695beedaac1145b1e259")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "ACS3-HMAC-SHA256 Credential=YourAccessKeyId,SignedHeaders=host;x-acs-action;x-acs-content-sha256;x-acs-date;x-acs-signature-nonce;x-acs-version,Signature=06563a9e1b43f5dfe96b81484da74bceab24a1d853912eee15083a6f0f3283c0")
    }

    func testCustom() async throws {
        let body = #"{"ok":true,"id":"abc","data":{"left.cents":"1250","list":[{"n":3}],"max":5000}}"#
        XCTAssertEqual(BalanceClient.numericFields(try JSONSerialization.jsonObject(with: Data(body.utf8))).map(\.path), ["data.left~1cents", "data.list.0.n", "data.max"])
        var c = config(.custom) { $0.custom.url = "https://api.example.com/v1/me"; $0.custom.header = "X-Key"; $0.custom.prefix = ""; $0.custom.multiplier = 0.01 }
        c.custom.remainingPath = "data.left~1cents"; c.custom.totalPath = "data.max"
        let client = BalanceClient { r in XCTAssertEqual(r.value(forHTTPHeaderField: "X-Key"), "k"); return (Data(body.utf8), 200) }
        let r = try await client.read(c, .init(key: "k"), now: now)
        XCTAssertEqual(r.main, Money(currency: "CNY", remaining: 12.5, total: 50))
        c.custom.remainingPath = "data.gone"
        let gone = c; let f = await failure(gone, body); XCTAssertNotNil(f) // 字段消失要报错，不是 0
        for bad in ["http://a.com", "https://u:p@a.com", "ftp://a.com", "https://", "a.com"] { XCTAssertNil(BalanceClient.customURL(bad), bad) }
        let header = await failure(config(.custom) { $0.custom.url = "https://a.com"; $0.custom.header = "X: y\r\nZ" }, body); XCTAssertNotNil(header)
    }

    func testErrorsAndRedirects() async {
        for (status, needsKey) in [(401, true), (403, true), (429, false), (500, false), (302, false)] {
            let f = await failure(config(.deepseek), "sk-test", status: status)
            XCTAssertEqual(f?.needsKey, needsKey, "\(status)"); XCTAssertFalse(f!.localizedDescription.contains("sk-test"))
        }
        let html = await failure(config(.deepseek), "<html>"); XCTAssertNotNil(html)
        let u = { URL(string: $0)! }
        XCTAssertTrue(BalanceClient.mayFollow(from: u("https://a.com/x"), to: u("https://a.com:443/y")))
        for bad in ["http://a.com/y", "https://b.com", "https://a.com.b.com", "https://a.com:8443", "https://x.a.com"] {
            XCTAssertFalse(BalanceClient.mayFollow(from: u("https://a.com/x"), to: u(bad)), bad)
        }
    }

    func testSpendEstimate() {
        var l = SpendLedger(); let id = UUID()
        func at(_ hours: Double, _ v: Double, _ currency: String = "CNY") { l.record(id, Money(currency: currency, remaining: v), at: now.addingTimeInterval(hours * 3600), calendar: utc) }
        at(-26, 100); at(-25, 90)            // 昨天花 10
        at(-1, 85); at(-0.5, 185); at(0, 180) // 今天花 5，充值 100 不算，再花 5
        let e = l.estimate(id, at: now, calendar: utc)!
        XCTAssertEqual(e.today, 10, accuracy: 1e-6); XCTAssertEqual(e.last7Days, 20, accuracy: 1e-6)
        XCTAssertEqual(e.since, now.addingTimeInterval(-26 * 3600))
        XCTAssertEqual(l.estimate(id, at: now.addingTimeInterval(7 * 86400), calendar: utc)?.last7Days, 0)
        at(1, 20, "USD") // 币种变了要重新开始，不能当成花了 160
        XCTAssertEqual(l.estimate(id, at: now, calendar: utc)?.today, 0)
        // 不满一天要写从什么时候算起
        var b = ProviderBalance(config: config(.deepseek), reading: BalanceReading(amounts: [Money(currency: "CNY", remaining: 1)], observedAt: now),
                                estimate: SpendEstimate(since: now, today: 0, last7Days: 0))
        XCTAssertTrue(b.spendText(at: now, calendar: utc)!.contains("起"))
        b.estimate?.since = now.addingTimeInterval(-86400); XCTAssertEqual(b.spendText(at: now, calendar: utc), "今天约花 ¥0.00")
        XCTAssertTrue(b.weekText(at: now, calendar: utc)!.contains("起约花")) // 只记了一天，不能写成近 7 天
        b.estimate?.since = now.addingTimeInterval(-8 * 86400); XCTAssertEqual(b.weekText(at: now, calendar: utc), "近 7 天约花 ¥0.00")
    }

    func testLevelsAndFormat() {
        func level(_ left: Double, _ low: Double? = 10) -> ProviderBalance.Level {
            ProviderBalance(config: config(.deepseek) { $0.lowLine = low }, reading: BalanceReading(amounts: [Money(currency: "CNY", remaining: left)], observedAt: now)).level
        }
        XCTAssertEqual([level(20), level(9), level(0), level(-1), level(1, nil)], [.normal, .low, .empty, .empty, .normal])
        XCTAssertNil(ProviderBalance(config: config(.deepseek), reading: BalanceReading(amounts: [Money(currency: "CNY", remaining: 5)], observedAt: now)).fraction) // 不知道总额就没有进度条
        XCTAssertEqual([Format.money(86.2, "CNY"), Format.money(-1234.5, "USD"), Format.money(0.0012, "USD"), Format.money(1200, "JPY"), Format.money(3, "KRW")],
                       ["¥86.20", "-$1,234.50", "$0.0012", "JP¥1,200", "KRW 3.00"])
    }

    func testEngineKeepsLastAmountAndNeverStoresSecrets() async throws {
        struct Keys: ProviderSecrets { func providerSecret(_ id: UUID) -> ProviderSecret? { .init(key: "sk-very-secret") } }
        final class Server: @unchecked Sendable { var status = 200, left = "100" }
        let server = Server(), file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        var c = config(.deepseek)
        let client = BalanceClient { _ in (Data(#"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"\#(server.left)"}]}"#.utf8), server.status) }
        let e = BalanceEngine(client: client, secrets: Keys(), ledgerFile: file, calendar: utc)
        await e.setConfigs([c]); await e.refresh(now: now)
        server.left = "97"; await e.refresh(now: now.addingTimeInterval(600))
        server.status = 500; await e.refresh(now: now.addingTimeInterval(1200))
        var b = await e.balances(now: now.addingTimeInterval(1200))
        XCTAssertEqual(b[0].amountText, "¥97.00"); XCTAssertNotNil(b[0].error); XCTAssertEqual(b[0].estimate?.today, 3)
        XCTAssertEqual(b[0].reading?.observedAt, now.addingTimeInterval(600)) // 失败时保留上次的时间
        let saved = try SnapshotStore.encoder().encode(UsageSnapshot(generatedAt: now, vendors: [], balances: b))
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("sk-very")); XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("sk-very"))
        // 重新打开后估算还在；改名不影响，换接口就清掉。
        let again = BalanceEngine(client: client, secrets: Keys(), ledgerFile: file, previous: b, calendar: utc)
        c.name = "新名字"; await again.setConfigs([c])
        b = await again.balances(now: now); XCTAssertEqual(b[0].estimate?.today, 3); XCTAssertEqual(b[0].name, "新名字")
        c.kind = .kimi; await again.setConfigs([c])
        b = await again.balances(now: now); XCTAssertNil(b[0].reading)
    }

    func testOldSnapshotStillReads() throws {
        let old = #"{"generatedAt":"2026-12-27T09:00:00Z","vendors":[]}"#
        XCTAssertNil(try SnapshotStore.decoder().decode(UsageSnapshot.self, from: Data(old.utf8)).balances)
    }

    /// `--log-file` 是全局参数，写在 `usage` 后面会被拒绝。这个假程序照 1.6.4 的规则办。
    func testAntigravityArgumentOrder() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin"), agy = bin.appendingPathComponent("agy")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try """
        #!/bin/sh
        [ "$1" = "--log-file" ] && shift 2
        [ "$*" = "usage --json" ] || { echo "Usage: agy usage [flags]" >&2; exit 2; }
        echo '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-5h","remaining_fraction":0.25}]}]}}}'
        """.write(to: agy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path)
        XCTAssertEqual(try AntigravityCLI.readLimits(home: home).windows.map(\.usedPercent), [75])
    }

    func testUsualLowLine() throws {
        XCTAssertEqual(ProviderConfig(kind: .deepseek, name: "").lowLine, 10)
        XCTAssertEqual(ProviderConfig(kind: .openrouter, name: "").lowLine, 2)
        var kimi = ProviderConfig(kind: .kimi, name: ""); kimi.region = .global; XCTAssertEqual(kimi.usualLowLine, 2)
        // 用户清空的提醒线，保存再读回来仍是空的。
        kimi.lowLine = nil
        XCTAssertNil(try JSONDecoder().decode(ProviderConfig.self, from: JSONEncoder().encode(kimi)).lowLine)
    }
}
