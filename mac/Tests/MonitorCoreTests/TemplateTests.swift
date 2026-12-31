import XCTest
@testable import MonitorCore

/// 每个模板都测三件事：成功、密钥无效、字段缺失。数据来自官方文档示例或编造，不联网。
final class TemplateTests: XCTestCase {
    let now = ISO8601DateFormatter().date(from: "2026-12-31T12:00:00Z")!
    func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    final class Log: @unchecked Sendable { var requests: [URLRequest] = [] }

    /// `routes` 按路径给返回；没有的路径返回 404。
    func client(_ routes: [String: [String]], status: Int = 200, log: Log = Log()) -> BalanceClient {
        BalanceClient { r in
            log.requests.append(r)
            guard let list = routes[r.url!.path] else { return (Data("{}".utf8), 404) }
            let seen = log.requests.filter { $0.url!.path == r.url!.path }.count
            return (Data(list[min(seen, list.count) - 1].utf8), status)
        }
    }

    struct Case {
        var kind: ProviderKind, path: String, body: String
        var header = "Authorization", value = "Bearer KEY"
        var change: (inout ProviderConfig) -> Void = { _ in }
        var check: (BalanceReading) -> Void
    }

    var cases: [Case] {[
        .init(kind: .stepfun, path: "/v1/accounts", body: #"{"object":"account","type":"prepaid","balance":26.5,"total_cash_balance":0,"total_voucher_balance":26.5}"#,
              change: { $0.currency = "USD"; $0.region = .global }) { XCTAssertEqual($0.main, Money(currency: "USD", remaining: 26.5)) },
        .init(kind: .minimax, path: "/v1/admin/balance", body: #"{"group_id":"1","available_amount":"-7.30","cash_balance":"0.00","currency":"CNY"}"#) {
            XCTAssertEqual($0.main, Money(currency: "CNY", remaining: -7.3)) },
        .init(kind: .novita, path: "/openapi/v1/billing/balance/detail", body: #"{"availableBalance":"1000000","cashBalance":"0"}"#) { XCTAssertEqual($0.main, Money(currency: "USD", remaining: 100)) },
        .init(kind: .vercel, path: "/v1/credits", body: #"{"balance":"95.50","token_pass":null,"total_used":"4.50"}"#) {
            XCTAssertEqual($0.main, Money(currency: "USD", remaining: 95.5)); XCTAssertEqual($0.spend, [.init("累计已用", 4.5)]) },
        .init(kind: .fal, path: "/v1/account/billing", body: #"{"username":"x","credits":{"current_balance":24.5,"currency":"USD"}}"#, value: "Key KEY") {
            XCTAssertEqual($0.main, Money(currency: "USD", remaining: 24.5)) },
        .init(kind: .venice, path: "/api/v1/billing/balance", body: #"{"canConsume":true,"consumptionCurrency":"DIEM","balances":{"diem":90.5,"usd":25},"diemEpochAllocation":100}"#) {
            XCTAssertEqual($0.amounts, [Money(currency: "USD", remaining: 25), Money(currency: "DIEM", remaining: 90.5, total: 100)]) },
        .init(kind: .poe, path: "/usage/current_balance", body: #"{"current_point_balance":1500}"#) { XCTAssertEqual($0.main, Money(currency: "积分", remaining: 1500)) },
        .init(kind: .elevenlabs, path: "/v1/user/subscription", body: #"{"character_count":17231,"character_limit":100000,"next_character_count_reset_unix":1798761600,"character_refresh_period":"monthly_period"}"#,
              header: "xi-api-key", value: "KEY") {
            XCTAssertEqual($0.main, Money(currency: "字符", remaining: 82769, used: 17231, total: 100000))
            XCTAssertEqual($0.period?.end, Date(timeIntervalSince1970: 1798761600)); XCTAssertNotNil($0.period?.start) },
        .init(kind: .xai, path: "/v1/billing/teams/team-1/prepaid/balance", body: #"{"changes":[],"total":{"val":"-1000"}}"#, change: { $0.teamID = "team-1" }) {
            XCTAssertEqual($0.main, Money(currency: "USD", remaining: 10)) },
        .init(kind: .openaiCosts, path: "/v1/organization/costs", body: #"{"data":[{"results":[{"amount":{"value":1.25,"currency":"usd"}},{"amount":{"value":0.5,"currency":"usd"}}]},{"results":[]}],"has_more":false,"next_page":null}"#) {
            XCTAssertEqual($0.main, Money(currency: "USD", used: 1.75)); XCTAssertEqual($0.isMonthly, true) },
        .init(kind: .claudeCosts, path: "/v1/organizations/analytics/cost", body: #"{"data":[{"cost":{"currency":"USD","amount":"41280.000000"}}],"has_more":false,"next_page":null}"#, header: "x-api-key", value: "KEY") {
            XCTAssertEqual($0.main, Money(currency: "USD", used: 412.8)) },
        .init(kind: .mistral, path: "/v1/admin/spending-cap", body: #"{"limits":{"completion":{"no_monthly_limit":false,"monthly_limit_reached":false,"usage":12.5,"usage_limit":50},"currency":"EUR"}}"#, header: "x-api-key", value: "KEY") {
            XCTAssertEqual($0.main, Money(currency: "EUR", remaining: 37.5, used: 12.5, total: 50)) },
        .init(kind: .together, path: "/v1/billing/usage", body: #"{"currency":"USD","data":[{"line_items":[{"type":"usage","cost":"1.10"},{"type":"fixed","cost":"2"}]}],"next_cursor":null}"#) {
            XCTAssertEqual($0.main!.used!, 3.1, accuracy: 1e-9); XCTAssertEqual($0.note, "统计到昨天") },
        .init(kind: .kimiCode, path: "/coding/v1/usages", body: #"{"usages":{"limit_5h":{"used_ratio":0.3,"reset_time":"2026-12-31T14:00:00.443553353Z"},"limit_7d":{"used_ratio":"0.2","reset_time":"2027-01-03T00:00:00Z"}}}"#) {
            XCTAssertEqual($0.windows?.map(\.minutes), [300, 10080]); XCTAssertEqual($0.windows?.map(\.usedPercent), [30, 20])
            XCTAssertEqual($0.windows?[0].resetsAt, self.date("2026-12-31T14:00:00Z")) },
        .init(kind: .glmPlan, path: "/api/monitor/usage/quota/limit", body: #"{"code":200,"success":true,"data":{"limits":[{"type":"TIME_LIMIT","unit":5,"number":1,"percentage":9},{"type":"TOKENS_LIMIT","unit":6,"number":1,"percentage":10,"nextResetTime":1799000000000},{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":42}]}}"#, value: "KEY") {
            XCTAssertEqual($0.windows?.map(\.minutes), [300, 10080]); XCTAssertEqual($0.windows?.map(\.usedPercent), [42, 10]) },
        .init(kind: .minimaxPlan, path: "/backend/account/token_plan/remains_percent", body: #"{"model_remains":[{"model_name":"general","current_interval_used_percent":"8%","current_interval_status":1,"end_time":1798725600000,"current_weekly_used_percent":"19%","current_weekly_status":1,"weekly_end_time":1799000000000}],"base_resp":{"status_code":0,"status_msg":"success"}}"#) {
            XCTAssertEqual($0.windows?.map(\.usedPercent), [8, 19]); XCTAssertEqual($0.windows?[0].resetsAt, Date(timeIntervalSince1970: 1798725600)) },
        .init(kind: .stepPlan, path: "/step_plan/v1/usage", body: #"{"quota":{"state":"known","allowed":true,"windows":[],"credit_buckets":[{"type":"subscription","total":"1600000000","remaining":"983000000","used_percent":38.5625,"resets_at_ms":null,"expires_at_ms":1799000000000}]}}"#) {
            XCTAssertEqual($0.main, Money(currency: "Credit", remaining: 983_000_000, total: 1_600_000_000)); XCTAssertEqual($0.period?.resets, false) },
        .init(kind: .tencent, path: "/", body: #"{"Response":{"Balance":126,"RealBalance":12650,"RequestId":"x"}}"#, header: "X-TC-Action", value: "DescribeAccountBalance") {
            XCTAssertEqual($0.main, Money(currency: "CNY", remaining: 126.5)) },
        .init(kind: .volcengine, path: "/", body: #"{"ResponseMetadata":{"Action":"QueryBalanceAcct"},"Result":{"AvailableBalance":"66.80","Currency":"CNY"}}"#, header: "Content-Type", value: "application/json") {
            XCTAssertEqual($0.main, Money(currency: "CNY", remaining: 66.8)) },
        .init(kind: .newapi, path: "/api/usage/token", body: #"{"code":true,"message":"ok","data":{"object":"token_usage","total_granted":5000000,"total_used":1000000,"total_available":4000000,"unlimited_quota":false,"expires_at":0}}"#,
              change: { $0.site = "https://relay.example.com/v1/" }) { XCTAssertEqual($0.main, Money(currency: "USD", remaining: 8, used: 2, total: 10)); XCTAssertNil($0.period) },
        .init(kind: .litellm, path: "/key/info", body: #"{"key":"x","info":{"spend":3.5,"max_budget":10,"budget_reset_at":"2027-01-01T00:00:00Z"}}"#, change: { $0.site = "http://localhost:4000" }) {
            XCTAssertEqual($0.main, Money(currency: "USD", remaining: 6.5, used: 3.5, total: 10)); XCTAssertEqual($0.period?.end, self.date("2027-01-01T00:00:00Z")) },
    ]}

    private let secret = ProviderSecret(key: "KEY", keyID: "EXAMPLEID")
    private func config(_ c: Case) -> ProviderConfig { var p = ProviderConfig(kind: c.kind, name: "x"); c.change(&p); return p }

    func testSuccess() async throws {
        for c in cases {
            let p = config(c), log = Log()
            let r = try await client([c.path: [c.body]], log: log).read(p, secret, now: now)
            c.check(r)
            let q = log.requests[0]
            XCTAssertEqual(q.value(forHTTPHeaderField: c.header), c.value, c.kind.rawValue)
            XCTAssertEqual(q.url?.host, p.host, c.kind.rawValue)
            XCTAssertEqual(q.httpMethod, p.kind.group == .clouds ? "POST" : "GET", c.kind.rawValue)
            XCTAssertFalse(q.url!.absoluteString.contains("KEY"), c.kind.rawValue) // 密钥不能进网址
        }
        // 以后加模板时不要漏测。
        let older: Set<ProviderKind> = [.deepseek, .kimi, .siliconflow, .openrouter, .aliyun, .custom, .manual]
        XCTAssertEqual(Set(cases.map(\.kind)), Set(ProviderKind.allCases).subtracting(older))
    }

    func testInvalidKey() async {
        // 有几家密钥无效时 HTTP 不是 401，按它们的实际返回来测。
        let special: [ProviderKind: (String, Int)] = [
            .glmPlan: (#"{"code":401,"msg":"token KEY expired","success":false}"#, 200),
            .minimaxPlan: (#"{"base_resp":{"status_code":1016,"status_msg":"invalid KEY"}}"#, 200),
            .tencent: (#"{"Response":{"Error":{"Code":"AuthFailure.SecretIdNotFound","Message":"EXAMPLEID"}}}"#, 200),
            .volcengine: (#"{"ResponseMetadata":{"Error":{"CodeN":100009,"Code":"InvalidAccessKey","Message":"EXAMPLEID"}}}"#, 401)]
        for c in cases {
            let (body, status) = special[c.kind] ?? (#"{"error":"bad KEY"}"#, 401)
            do { _ = try await client([c.path: [body]], status: status).read(config(c), secret, now: now); XCTFail(c.kind.rawValue) } catch {
                let f = error as? BalanceFailure
                XCTAssertEqual(f?.needsKey, true, c.kind.rawValue)
                XCTAssertFalse(error.localizedDescription.contains("KEY") || error.localizedDescription.contains("EXAMPLEID"), c.kind.rawValue)
                if let hint = c.kind.info.keyHint { XCTAssertTrue(error.localizedDescription.contains(hint), c.kind.rawValue) } // 说明要哪一种密钥
            }
        }
    }

    func testMissingFields() async {
        for c in cases {
            for body in ["{}", "[]", #"{"data":{},"credits":{},"balances":{},"total":{},"limits":{},"usages":{},"quota":{},"info":{},"Response":{},"Result":{},"base_resp":{"status_code":0}}"#] {
                do { let r = try await client([c.path: [body]]).read(config(c), secret, now: now); XCTFail("\(c.kind) \(r)") }
                catch { XCTAssertFalse(error.localizedDescription.isEmpty); XCTAssertNotNil(error as? BalanceFailure, c.kind.rawValue) }
            }
        }
    }

    func testPagingAndQueries() async throws {
        let openai = Log()
        let r = try await client(["/v1/organization/costs": [#"{"data":[{"results":[{"amount":{"value":1}}]}],"has_more":true,"next_page":"a+b="}"#, #"{"data":[{"results":[{"amount":{"value":2}}]}],"has_more":false}"#]], log: openai)
            .read(ProviderConfig(kind: .openaiCosts, name: ""), secret, now: now)
        XCTAssertEqual(r.main?.used, 3)
        XCTAssertEqual(openai.requests.map { $0.url!.query! }, ["start_time=1796083200&bucket_width=1d&limit=31", "start_time=1796083200&bucket_width=1d&limit=31&page=a%2Bb%3D"])
        let together = Log()
        _ = try await client(["/v1/billing/usage": [#"{"data":[],"next_cursor":"c1"}"#, #"{"data":[],"next_cursor":null}"#]], log: together).read(ProviderConfig(kind: .together, name: ""), secret, now: now)
        XCTAssertEqual(together.requests.map { $0.url!.query! }, ["month=2026-12", "month=2026-12&after=c1"])
        let claude = Log()
        _ = try? await client(["/v1/organizations/analytics/cost": [#"{"data":[],"has_more":false}"#]], log: claude).read(ProviderConfig(kind: .claudeCosts, name: ""), secret, now: now)
        XCTAssertEqual(claude.requests[0].url!.query!, "starting_at=2026-12-01T00%3A00%3A00Z")
        XCTAssertNil(claude.requests[0].value(forHTTPHeaderField: "Authorization"))
    }

    func testXAITeamIsLookedUp() async throws {
        let c = client(["/auth/management-keys/validation": [#"{"scope":"SCOPE_TEAM","scopeId":"t-9"}"#], "/v1/billing/teams/t-9/prepaid/balance": [#"{"total":{"val":"0"}}"#]])
        let r = try await c.read(ProviderConfig(kind: .xai, name: ""), secret, now: now); XCTAssertEqual(r.main?.remaining, 0)
        var bad = ProviderConfig(kind: .xai, name: ""); bad.teamID = "a/../b"
        do { _ = try await c.read(bad, secret, now: now); XCTFail() } catch {}
    }

    func testVeniceFallsBackToDiem() throws {
        let o = Parse.object(Data(#"{"balances":{"diem":40,"usd":null},"diemEpochAllocation":100}"#.utf8))!
        let r = try BalanceClient.venice(o, now); XCTAssertEqual(r.amounts, [Money(currency: "DIEM", remaining: 40, total: 100)])
    }

    func testPlanVariants() throws {
        func object(_ s: String) -> [String: Any] { Parse.object(Data(s.utf8))! }
        // Kimi 旧格式，数字是字符串。
        let old = try BalanceClient.kimiCode(object(#"{"usage":{"limit":"100","used":"40","resetTime":"2027-01-03T00:00:00Z"},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","remaining":"75"}}]}"#), now)
        XCTAssertEqual(old.windows?.map(\.minutes), [300, 10080]); XCTAssertEqual(old.windows?.map(\.usedPercent), [25, 40])
        // GLM 没有 unit 时：只有一项按官方插件算 5 小时；重置时间超过 5 小时的只能是每周；分不清就不写时长。
        let one = try BalanceClient.glmPlan(object(#"{"data":{"limits":[{"type":"TOKENS_LIMIT","percentage":5}]}}"#), now); XCTAssertEqual(one.windows?.map(\.minutes), [300])
        let week = Int(now.timeIntervalSince1970 + 90_000) * 1000
        let two = try BalanceClient.glmPlan(object(#"{"data":{"limits":[{"type":"TOKENS_LIMIT","percentage":5},{"type":"TOKENS_LIMIT","percentage":6,"nextResetTime":\#(week)}]}}"#), now)
        XCTAssertEqual(two.windows?.map(\.label), ["额度", "7 天"])
        // MiniMax 状态 3 是不限额。
        let half = try BalanceClient.minimaxPlan(object(#"{"model_remains":[{"current_interval_status":3,"current_weekly_status":2,"current_weekly_used_percent":"100%"}],"base_resp":{"status_code":0}}"#), now)
        XCTAssertEqual(half.windows?.map(\.minutes), [10080])
        let free = try BalanceClient.minimaxPlan(object(#"{"model_remains":[{"current_interval_status":3,"current_weekly_status":3}],"base_resp":{"status_code":0}}"#), now); XCTAssertTrue(free.isUnlimited)
        var b = ProviderBalance(config: ProviderConfig(kind: .kimiCode, name: ""), reading: old); XCTAssertEqual(b.tightestWindow(at: now)?.minutes, 10080)
        b.reading?.windows?[1].resetsAt = now; XCTAssertEqual(b.tightestWindow(at: now)?.minutes, 300) // 重置过的不算
    }

    func testRelays() async throws {
        for (typed, clean) in [("https://a.com/", "https://a.com"), ("https://a.com/v1/", "https://a.com"), (" a.com/sub/V1 ", "https://a.com/sub"), ("http://127.0.0.1:3000/v1", "http://127.0.0.1:3000")] {
            XCTAssertEqual(BalanceClient.siteURL(typed)?.absoluteString, clean)
        }
        for bad in ["", "http://a.com", "https://u:p@a.com", "https://a.com/?k=1"] { XCTAssertNil(BalanceClient.siteURL(bad), bad) }
        var c = ProviderConfig(kind: .newapi, name: ""); c.site = "https://a.com/sub/v1"
        XCTAssertEqual(c.currency, "USD")
        // 旧站点没有新接口（404 或返回网页）时改用账单接口。
        let billing = ["/sub/v1/dashboard/billing/subscription": [#"{"hard_limit_usd":20}"#], "/sub/v1/dashboard/billing/usage": [#"{"total_usage":550}"#]]
        for extra in [[:], ["/sub/api/usage/token": ["<html>"]]] as [[String: [String]]] {
            let r = try await client(billing.merging(extra) { a, _ in a }).read(c, secret, now: now)
            XCTAssertEqual(r.main, Money(currency: "USD", remaining: 14.5, used: 5.5, total: 20))
        }
        let open = try await client(["/sub/api/usage/token": [#"{"data":{"unlimited_quota":true,"total_available":0,"total_used":500000}}"#]]).read(c, secret, now: now)
        XCTAssertTrue(open.isUnlimited); XCTAssertEqual(open.spend, [.init("累计已用", 1)])
        let huge = try BalanceClient.newapiBilling(["hard_limit_usd": 100_000_000], ["total_usage": 100], c, now); XCTAssertTrue(huge.isUnlimited)
        do { _ = try await client(["/sub/api/usage/token": [#"{"success":false,"message":"KEY"}"#]]).read(c, secret, now: now); XCTFail() } catch { XCTAssertEqual((error as? BalanceFailure)?.needsKey, true) }
        // LiteLLM 没有设预算时只有已用。
        let none = try BalanceClient.litellm(["info": ["spend": 2.5, "max_budget": NSNull()] as [String: Any]], now)
        XCTAssertEqual(none.main, Money(currency: "USD", used: 2.5))
        XCTAssertEqual(ProviderBalance(config: ProviderConfig(kind: .litellm, name: ""), reading: none).amountLabel(at: now), "已用")
    }

    /// 参考值由官方示例算出：腾讯云 signature-process-demo、火山引擎 volc-openapi-demos 的 Python 版，只换成了假密钥。
    func testCloudSignatures() {
        let t = CloudSigner.tencent(host: "cvm.tencentcloudapi.com", service: "cvm", action: "DescribeInstances", version: "2017-03-12",
                                    body: #"{"Limit": 1, "Filters": [{"Values": ["\u672a\u547d\u540d"], "Name": "instance-name"}]}"#,
                                    keyID: "EXAMPLEID", secret: "EXAMPLEKEY", date: Date(timeIntervalSince1970: 1_551_113_065))
        XCTAssertEqual(t.value(forHTTPHeaderField: "Authorization"), "TC3-HMAC-SHA256 Credential=EXAMPLEID/2019-02-25/cvm/tc3_request, SignedHeaders=content-type;host;x-tc-action, Signature=47806232d1609361bab703f0f171e49f2b129e34b0206c55e04b575763eb21ab")
        let v = CloudSigner.volcengine(host: "open.volcengineapi.com", service: "billing", region: "cn-beijing", query: ["Version": "2022-01-01", "Action": "QueryBalanceAcct"],
                                       body: "{}", type: "application/json", keyID: "EXAMPLEID", secret: "EXAMPLEKEY", date: now)
        XCTAssertEqual(v.value(forHTTPHeaderField: "Authorization"), "HMAC-SHA256 Credential=EXAMPLEID/20261231/cn-beijing/billing/request, SignedHeaders=content-type;host;x-content-sha256;x-date, Signature=7743c370adeb202497068b678950f1817dc318489848f59a8e8637bcaa0c91a8")
    }

    func testCloudErrorsNameTheProblem() {
        for (code, text) in [("AuthFailure.SignatureFailure", "SecretKey"), ("AuthFailure.SignatureExpire", "时间"), ("UnauthorizedOperation.CamNoAuth", "权限"), ("AuthFailure.UnauthorizedOperation", "权限")] {
            XCTAssertThrowsError(try BalanceClient.tencent(["Response": ["Error": ["Code": code, "Message": "secret"]]], .china, now)) { XCTAssertTrue($0.localizedDescription.contains(text), code) }
        }
        for (code, text) in [("SignatureDoesNotMatch", "Secret"), ("AccessDenied", "权限")] {
            XCTAssertThrowsError(try BalanceClient.volcengine(Data(#"{"ResponseMetadata":{"Error":{"Code":"\#(code)"}}}"#.utf8), 403, now)) { XCTAssertTrue($0.localizedDescription.contains(text), code) }
        }
    }

    // MARK: 自己添加

    func testKeylessAndLocalCustomAPI() async throws {
        var c = ProviderConfig(kind: .custom, name: "x"); c.custom.url = "http://localhost:8080/me"; c.custom.remainingPath = "n"; c.currency = "次"; c.isKeyless = true
        let log = Log(), r = try await client(["/me": [#"{"n":12}"#]], log: log).read(c, .init(key: ""), now: now)
        XCTAssertNil(log.requests[0].value(forHTTPHeaderField: "Authorization")); XCTAssertEqual(ProviderBalance(config: c, reading: r).amountText, "12 次")
        for bad in ["http://192.168.1.2/me", "http://localhost.evil.com/me", "http://u@localhost/"] { XCTAssertNil(BalanceClient.customURL(bad), bad) }
        c.custom.multiplier = 0; let zero = c
        do { _ = try await client(["/me": [#"{"n":12}"#]]).read(zero, .init(key: ""), now: now); XCTFail() } catch {}
        // 不需要密钥时不去查钥匙串。
        struct Locked: ProviderSecrets { func providerSecret(_ id: UUID) throws -> ProviderSecret? { XCTFail(); return nil } }
        c.custom.multiplier = 1
        let e = BalanceEngine(client: client(["/me": [#"{"n":12}"#]]), secrets: Locked()); await e.setConfigs([c]); await e.refresh(now: now)
        let b = await e.balances(now: now); XCTAssertEqual(b[0].amountText, "12 次")
        let u = { URL(string: $0)! }
        XCTAssertTrue(BalanceClient.mayFollow(from: u("http://localhost:1/a"), to: u("http://localhost:1/b")))
        XCTAssertFalse(BalanceClient.mayFollow(from: u("http://localhost:1/a"), to: u("http://localhost:2/b")))
        XCTAssertFalse(BalanceClient.mayFollow(from: u("https://localhost/a"), to: u("http://localhost:443/b")))
    }

    func testManualRecord() async {
        func balance(_ ago: Double, end: Date? = nil, total: Double? = nil) -> ProviderBalance {
            var c = ProviderConfig(kind: .manual, name: "Gemini"); c.currency = "USD"
            c.manual = ManualRecord(remaining: 20, total: total, endsAt: end, updatedAt: now.addingTimeInterval(-ago * 86400))
            return ProviderBalance(config: c, reading: c.manualReading)
        }
        XCTAssertEqual(balance(0).manualText(at: now)?.text, "手动填写 · 今天更新")
        XCTAssertEqual(balance(3).manualText(at: now)?.text, "手动填写 · 3 天前更新"); XCTAssertEqual(balance(3).manualText(at: now)?.isOld, false)
        XCTAssertEqual(balance(7).manualText(at: now)?.isOld, true)
        XCTAssertEqual(balance(1, end: now).manualText(at: now)?.text, "已到期，请更新")
        XCTAssertNil(balance(0).fraction); XCTAssertEqual(balance(0, total: 80).fraction, 0.25)
        XCTAssertNil(balance(0).reading?.period)
        XCTAssertEqual(balance(5, end: now.addingTimeInterval(5 * 86400)).reading!.period!.window.timeFraction(at: now)!, 0.5, accuracy: 0.001)
        // 不查询、不估算。
        struct Locked: ProviderSecrets { func providerSecret(_ id: UUID) throws -> ProviderSecret? { XCTFail(); return nil } }
        var c = ProviderConfig(kind: .manual, name: "x"); c.manual = ManualRecord(remaining: 5, updatedAt: now)
        let e = BalanceEngine(client: BalanceClient { _ in XCTFail(); return (Data(), 200) }, secrets: Locked())
        await e.setConfigs([c]); await e.refresh(now: now); c.manual?.remaining = 3; await e.setConfigs([c]); await e.refresh(now: now)
        let b = await e.balances(now: now); XCTAssertEqual(b[0].reading?.main?.remaining, 3); XCTAssertNil(b[0].estimate); XCTAssertNil(b[0].error)
    }

    func testUnitsAndMonthLabel() {
        XCTAssertEqual([Format.money(1500, "积分"), Format.money(12.5, "Token"), Format.money(90.5, "DIEM"), Format.money(3, "KRW")], ["1,500 积分", "12.50 Token", "90.50 DIEM", "KRW 3.00"])
        var r = BalanceReading(amounts: [Money(currency: "USD", used: 5)], observedAt: now); r.isMonthly = true
        let b = ProviderBalance(config: ProviderConfig(kind: .openaiCosts, name: ""), reading: r)
        XCTAssertEqual(b.amountLabel(at: now), "本月已用"); XCTAssertEqual(b.amountLabel(at: now.addingTimeInterval(86400)), "12 月已用")
    }

    // MARK: 目录和旧设置

    func testSearch() {
        func top(_ q: String) -> [String] { ProviderCatalog.search(q).map(\.id) }
        for (q, id) in [("通义", "aliyun"), ("qwen", "aliyun"), ("豆包", "volcengine"), ("混元", "tencent"), ("glm", "glmPlan"), ("智谱", "glmPlan"), ("智谱", "manual-智谱 API 余额"), ("GPT", "openaiCosts"),
                        ("one api", "newapi"), ("中转", "newapi"), ("moonshot", "kimi"), ("gemini", "manual-Gemini API"), ("谷歌", "manual-Gemini API"), ("Eleven labs", "elevenlabs"), ("千帆", "manual-百度千帆"), ("手动", "manual")] {
            XCTAssertTrue(top(q).contains(id), "\(q) \(top(q))")
        }
        XCTAssertEqual(top("deepseek").first, "deepseek"); XCTAssertTrue(top("不存在的服务").isEmpty); XCTAssertTrue(top("  ").isEmpty)
        let all = ProviderGroup.allCases.flatMap(ProviderCatalog.items)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count); XCTAssertEqual(all.count, ProviderKind.allCases.count + ProviderCatalog.presets.count)
        // 图标文件都在。
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/Icons")
        for i in all.compactMap(\.icon) { XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(i + ".svg").path), i) }
        for k in ProviderKind.allCases where k.group != .own && k.group != .relays { XCTAssertNotNil(k.info.china ?? k.info.global, k.rawValue) }
    }

    /// 0.6 写下的设置和快照要原样读出来，编号不变才能找到钥匙串里的密钥。
    func testReadsSettingsFrom06() throws {
        let old = #"""
        [{"currency":"CNY","custom":{"header":"Authorization","multiplier":1,"prefix":"Bearer ","url":""},"id":"11111111-1111-1111-1111-111111111111","kind":"deepseek","lowLine":10,"name":"DeepSeek","region":"china","showsInMenu":true,"showsInWidget":false},
         {"currency":"CNY","custom":{"header":"Authorization","multiplier":1,"prefix":"Bearer ","url":""},"id":"22222222-2222-2222-2222-222222222222","kind":"kimi","name":"工作","region":"global","fullAmount":50,"showsInMenu":false,"showsInWidget":true},
         {"currency":"EUR","custom":{"header":"X-Key","multiplier":0.01,"prefix":"","remainingPath":"data.left","url":"https://api.example.com/v1/me"},"id":"33333333-3333-3333-3333-333333333333","kind":"custom","name":"中转","region":"china","showsInMenu":true,"showsInWidget":true}]
        """#
        let list = try SnapshotStore.decoder().decode([ProviderConfig].self, from: Data(old.utf8))
        XCTAssertEqual(list.map(\.id.uuidString), ["11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222", "33333333-3333-3333-3333-333333333333"])
        XCTAssertEqual(list.map(\.name), ["DeepSeek", "工作", "中转"]); XCTAssertEqual(list.map(\.showsInMenu), [true, false, true]); XCTAssertEqual(list.map(\.showsInWidget), [false, true, true])
        XCTAssertEqual(list.map(\.host), ["api.deepseek.com", "api.moonshot.ai", "api.example.com"]); XCTAssertEqual(list.map(\.lowLine), [10, nil, nil]); XCTAssertEqual(list[1].fullAmount, 50)
        XCTAssertEqual(list[2].custom.remainingPath, "data.left"); XCTAssertEqual(list[2].custom.multiplier, 0.01)
        XCTAssertEqual(try SnapshotStore.decoder().decode([ProviderConfig].self, from: SnapshotStore.encoder().encode(list)), list)

        let snapshot = #"{"generatedAt":"2026-12-28T09:00:00Z","vendors":[],"balances":[{"id":"11111111-1111-1111-1111-111111111111","kind":"deepseek","name":"DeepSeek","needsKey":false,"showsInMenu":true,"showsInWidget":true,"reading":{"amounts":[{"currency":"CNY","remaining":86.2}],"isBlocked":false,"isUnlimited":false,"observedAt":"2026-12-28T09:00:00Z","spend":[]}}]}"#
        XCTAssertEqual(try SnapshotStore.decoder().decode(UsageSnapshot.self, from: Data(snapshot.utf8)).balances?[0].amountText, "¥86.20")
    }
}
