import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct BalanceFailure: LocalizedError, Equatable {
    public var errorDescription: String?
    /// 要用户换密钥才能解决。
    public var needsKey: Bool
    var status: Int?
    /// 返回的不是数据，例如一个网页。
    var isUnreadable = false
    init(_ m: String, needsKey: Bool = false, status: Int? = nil) { errorDescription = m; self.needsKey = needsKey; self.status = status }
}

/// 自定义接口返回里的一个数字。
public struct NumericField: Equatable, Identifiable, Sendable {
    public var path: String, value: Double
    public var id: String { path }
    public init(path: String, value: Double) { self.path = path; self.value = value }
}

/// 查询余额。密钥只放在请求头里，只发给该服务商的主机；错误文字里不带接口原文。
public struct BalanceClient: Sendable {
    let fetch: HTTPFetch
    public init(fetch: HTTPFetch? = nil) { self.fetch = fetch ?? Self.live }

    public func read(_ c: ProviderConfig, _ secret: ProviderSecret, now: Date = Date()) async throws -> BalanceReading {
        if c.kind != .custom, secret.key.isEmpty { throw BalanceFailure("还没有填写密钥", needsKey: true) }
        guard secret.key.allSatisfy({ $0.isASCII && !$0.isWhitespace && !$0.isNewline }) else {
            throw BalanceFailure("密钥里有空格或其他不该有的字符", needsKey: true)
        }
        switch c.kind {
        case .deepseek: return try Self.deepseek(try await get(c, "/user/balance", secret), now)
        case .kimi: return try Self.kimi(try await get(c, "/v1/users/me/balance", secret), c.region, now)
        case .siliconflow: return try Self.siliconflow(try await get(c, "/v1/user/info", secret), c.currency, now)
        case .openrouter:
            let key = try await get(c, "/api/v1/key", secret)
            // 管理密钥能查整个账号的余额，普通密钥只能查自己的上限。
            if (key["data"] as? JSON)?["is_management_key"] as? Bool == true {
                return try Self.openrouterCredits(try await get(c, "/api/v1/credits", secret), key, now)
            }
            return try Self.openrouterKey(key, now)
        case .aliyun: return try await aliyun(c, secret, now)
        case .stepfun: return try Self.stepfun(try await get(c, "/v1/accounts", secret), c.currency, now)
        case .minimax: return try Self.minimax(try await get(c, "/v1/admin/balance", secret), now)
        case .novita: return try Self.novita(try await get(c, "/openapi/v1/billing/balance/detail", secret), now)
        case .vercel: return try Self.vercel(try await get(c, "/v1/credits", secret), now)
        case .fal: return try Self.fal(try await get(c, "/v1/account/billing", secret, query: [("expand", "credits")], headers: ["Authorization": "Key \(secret.key)"]), now)
        case .venice: return try Self.venice(try await get(c, "/api/v1/billing/balance", secret), now)
        case .poe: return try Self.poe(try await get(c, "/usage/current_balance", secret), now)
        case .elevenlabs: return try Self.elevenlabs(try await get(c, "/v1/user/subscription", secret, headers: ["xi-api-key": secret.key]), now)
        case .xai:
            let team = try await xaiTeam(c, secret)
            return try Self.xai(try await get(c, "/v1/billing/teams/\(team)/prepaid/balance", secret), now)
        case .openaiCosts: return try await openaiCosts(c, secret, now)
        case .claudeCosts: return try await claudeCosts(c, secret, now)
        case .mistral: return try Self.mistral(try await get(c, "/v1/admin/spending-cap", secret, headers: ["x-api-key": secret.key]), now)
        case .together: return try await together(c, secret, now)
        case .kimiCode: return try Self.kimiCode(try await get(c, "/coding/v1/usages", secret), now)
        // 这家的密钥直接放在请求头里，不加 Bearer。
        case .glmPlan: return try Self.glmPlan(try await get(c, "/api/monitor/usage/quota/limit", secret, headers: ["Authorization": secret.key]), now)
        case .minimaxPlan: return try Self.minimaxPlan(try await get(c, "/backend/account/token_plan/remains_percent", secret), now)
        case .stepPlan: return try Self.stepPlan(try await get(c, "/step_plan/v1/usage", secret), now)
        case .tencent: return try await tencent(c, secret, now)
        case .volcengine: return try await volcengine(c, secret, now)
        case .newapi: return try await newapi(c, secret, now)
        case .litellm: return try Self.litellm(try await site(c, "/key/info", secret), now)
        case .custom: return try Self.custom(try await customObject(c, secret), c, now)
        case .manual: throw BalanceFailure("手动记录不联网")
        }
    }

    /// 自定义接口的「测试」：列出返回里所有的数字供用户挑选。
    public func fields(_ c: ProviderConfig, _ secret: ProviderSecret) async throws -> [NumericField] {
        let list = Self.numericFields(try await customObject(c, secret))
        guard !list.isEmpty else { throw BalanceFailure("接口有返回，但里面没有数字") }
        return list
    }

    // MARK: 请求

    /// 默认用 Bearer；`headers` 不为空时完全按它来。
    func get(_ c: ProviderConfig, _ path: String, _ secret: ProviderSecret, query: [(String, String)] = [], headers: [String: String]? = nil) async throws -> JSON {
        try await object(URL(string: "https://\(c.host!)\(path)")!, query, headers ?? ["Authorization": "Bearer \(secret.key)"], c.kind.info.keyHint)
    }

    /// 中转站：路径接在用户填的网址后面。
    func site(_ c: ProviderConfig, _ path: String, _ secret: ProviderSecret) async throws -> JSON {
        guard let base = Self.siteURL(c.site ?? "") else { throw BalanceFailure("网址要以 https:// 开头，并且不能带用户名或密码") }
        return try await object(base.appendingPathComponent(path), [], ["Authorization": "Bearer \(secret.key)"], nil)
    }

    private func object(_ url: URL, _ query: [(String, String)], _ headers: [String: String], _ hint: String?) async throws -> JSON {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.percentEncodedQuery = query.map { "\($0.0)=\(Self.queryEncode($0.1))" }.joined(separator: "&") }
        var r = URLRequest(url: parts.url!)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        guard let o = try await send(r, hint: hint) as? JSON else { throw Self.unreadable }
        return o
    }
    /// 翻页参数里可能有 + 和 =，要完整转义。
    private static func queryEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")) ?? ""
    }
    static let unreadable: BalanceFailure = { var f = BalanceFailure("返回的内容无法识别，请检查网址"); f.isUnreadable = true; return f }()

    func load(_ r: URLRequest) async throws -> (Data, Int) {
        do { return try await fetch(r) } catch let e as URLError {
            throw BalanceFailure(e.code == .timedOut ? "连接超时" : e.code == .notConnectedToInternet ? "没有网络连接"
                : [.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .secureConnectionFailed].contains(e.code)
                ? "对方的安全证书有问题，没有发送密钥" : "连接不上服务商")
        }
    }

    func send(_ r: URLRequest, hint: String?) async throws -> Any {
        let (data, status) = try await load(r)
        if let f = Self.httpFailure(status, hint: hint) { throw f }
        guard let o = try? JSONSerialization.jsonObject(with: data) else { throw Self.unreadable }
        return o
    }

    /// `hint` 说明这家要哪一种密钥，密钥被拒绝时一起显示。
    static func httpFailure(_ status: Int, hint: String? = nil) -> BalanceFailure? {
        let more = hint.map { "。" + $0 } ?? ""
        func fail(_ m: String, needsKey: Bool = false) -> BalanceFailure { BalanceFailure(m, needsKey: needsKey, status: status) }
        switch status {
        case 200..<300: return nil
        case 300..<400: return fail("服务商要跳转到别的地址，为保护密钥没有跟随")
        case 401: return fail("密钥无效或已过期" + more, needsKey: true)
        case 403: return fail("这个密钥没有查看余额的权限" + more, needsKey: true)
        case 404: return fail("接口地址不存在（404）")
        case 429: return fail("请求太频繁，稍后自动重试")
        case 500...: return fail("服务商暂时出错（\(status)）")
        default: return fail("接口返回错误 \(status)")
        }
    }

    private static func number(_ v: Any?) throws -> Double {
        guard let d = amount(v) else { throw BalanceFailure("返回里没有余额") }
        return d
    }
    /// 数字、数字字符串，允许千位逗号；布尔值不算。
    static func amount(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return isBool(n) || !n.doubleValue.isFinite ? nil : n.doubleValue }
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces),
              s.range(of: #"^-?(\d+|\d{1,3}(,\d{3})+)(\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return Double(s.replacingOccurrences(of: ",", with: ""))
    }
    private static func isBool(_ n: NSNumber) -> Bool { String(cString: n.objCType) == "c" }

    // MARK: 各家

    static func deepseek(_ o: JSON, _ now: Date) throws -> BalanceReading {
        guard let rows = o["balance_infos"] as? [JSON], !rows.isEmpty else { throw BalanceFailure("返回里没有余额") }
        let all = try rows.map { Money(currency: $0["currency"] as? String ?? "CNY", remaining: try number($0["total_balance"])) }
        // 有钱的币种排前面，空的不显示；全空时留第一个。
        let filled = all.filter { $0.remaining != 0 }
        var r = BalanceReading(amounts: filled.isEmpty ? [all[0]] : filled, observedAt: now)
        r.isBlocked = o["is_available"] as? Bool == false
        return r
    }

    static func kimi(_ o: JSON, _ region: ProviderRegion, _ now: Date) throws -> BalanceReading {
        guard amount(o["code"]) ?? 0 == 0, let d = o["data"] as? JSON else { throw BalanceFailure("服务商没有返回余额") }
        return BalanceReading(amounts: [Money(currency: region == .china ? "CNY" : "USD", remaining: try number(d["available_balance"]))], observedAt: now)
    }

    static func siliconflow(_ o: JSON, _ currency: String, _ now: Date) throws -> BalanceReading {
        guard amount(o["code"]) ?? 20000 == 20000, let d = o["data"] as? JSON else { throw BalanceFailure("服务商没有返回余额") }
        return BalanceReading(amounts: [Money(currency: currency, remaining: try number(d["totalBalance"]))], observedAt: now)
    }

    private static func openrouterSpend(_ d: JSON) -> [BalanceReading.Spend] {
        [("今天花费", "usage_daily"), ("本周花费", "usage_weekly"), ("本月花费", "usage_monthly")].compactMap { label, key in amount(d[key]).map { .init(label, $0) } }
    }

    static func openrouterKey(_ o: JSON, _ now: Date) throws -> BalanceReading {
        guard let d = o["data"] as? JSON else { throw BalanceFailure("服务商没有返回余额") }
        var r = BalanceReading(amounts: [Money(currency: "USD", remaining: amount(d["limit_remaining"]), used: amount(d["usage"]), total: amount(d["limit"]))], observedAt: now)
        r.spend = openrouterSpend(d)
        if r.amounts[0].remaining == nil {
            // 只有明确写着没有上限才算，字段缺失是格式变了。
            guard d["limit"] is NSNull || d["limit_remaining"] is NSNull else { throw BalanceFailure("返回里没有余额") }
            r.isUnlimited = true
        }
        return r
    }

    static func openrouterCredits(_ o: JSON, _ key: JSON, _ now: Date) throws -> BalanceReading {
        guard let d = o["data"] as? JSON else { throw BalanceFailure("服务商没有返回余额") }
        let bought = try number(d["total_credits"]), used = try number(d["total_usage"])
        // 累计充值不是「总额」，用它画进度条会越来越短，所以不给 total。
        return BalanceReading(amounts: [Money(currency: "USD", remaining: bought - used)], observedAt: now)
    }

    // MARK: 自定义接口

    /// 只接受 HTTPS 地址，本机地址可以用 HTTP；地址里不能带用户名或密码。
    public static func customURL(_ s: String) -> URL? {
        guard let c = URLComponents(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = c.scheme?.lowercased(),
              let h = c.host, !h.isEmpty, c.user == nil, c.password == nil, c.fragment == nil,
              scheme == "https" || scheme == "http" && isLocal(h) else { return nil }
        return c.url
    }
    static func isLocal(_ host: String) -> Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()) }

    private func customObject(_ c: ProviderConfig, _ secret: ProviderSecret) async throws -> Any {
        guard let url = Self.customURL(c.custom.url) else { throw BalanceFailure("地址要以 https:// 开头，并且不能带用户名或密码") }
        guard c.custom.multiplier > 0, c.custom.multiplier.isFinite else { throw BalanceFailure("倍数要大于 0") }
        guard secret.key.allSatisfy({ $0.isASCII && !$0.isWhitespace && !$0.isNewline }) else { throw BalanceFailure("密钥里有空格或其他不该有的字符", needsKey: true) }
        var r = URLRequest(url: url)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if !secret.key.isEmpty {
            let header = c.custom.header.trimmingCharacters(in: .whitespaces)
            guard header.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil,
                  c.custom.prefix.allSatisfy({ $0.isASCII && !$0.isNewline }) else { throw BalanceFailure("请求头名称或前缀里有不该有的字符") }
            r.setValue(c.custom.prefix + secret.key, forHTTPHeaderField: header)
        }
        return try await send(r, hint: nil)
    }

    static func numericFields(_ value: Any, limit: Int = 200) -> [NumericField] {
        var out: [NumericField] = []
        func walk(_ v: Any, _ path: [String]) {
            guard out.count < limit, path.count < 12 else { return }
            if let o = v as? JSON { for k in o.keys.sorted() { walk(o[k]!, path + [k]) } }
            else if let a = v as? [Any] { for (i, e) in a.enumerated().prefix(50) { walk(e, path + ["\(i)"]) } }
            else if let n = amount(v) { out.append(NumericField(path: path.map(escape).joined(separator: "."), value: n)) }
        }
        walk(value, [])
        return out
    }
    private static func escape(_ k: String) -> String { k.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: ".", with: "~1") }

    static func custom(_ value: Any, _ c: ProviderConfig, _ now: Date) throws -> BalanceReading {
        func pick(_ path: String?) throws -> Double? {
            guard let path else { return nil }
            var v: Any? = value
            for part in path.components(separatedBy: ".") {
                let key = part.replacingOccurrences(of: "~1", with: ".").replacingOccurrences(of: "~0", with: "~")
                if let o = v as? JSON { v = o[key] } else if let a = v as? [Any], let i = Int(key), a.indices.contains(i) { v = a[i] } else { v = nil }
            }
            guard let d = amount(v) else { throw BalanceFailure("返回里找不到之前选的数字，请重新测试") }
            return d * c.custom.multiplier
        }
        var m = Money(currency: c.currency, remaining: try pick(c.custom.remainingPath), used: try pick(c.custom.usedPath), total: try pick(c.custom.totalPath))
        if m.remaining == nil, let t = m.total, let u = m.used { m.remaining = t - u }
        guard m.remaining != nil || m.used != nil else { throw BalanceFailure("请选择哪个数字是剩余或已用") }
        return BalanceReading(amounts: [m], observedAt: now)
    }

    // MARK: 网络

    /// 不存 cookie 和缓存，不跟随跨主机跳转。
    static let live: HTTPFetch = { request in
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCache = nil
        c.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: c, delegate: SameHostOnly(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func mayFollow(from: URL?, to: URL?) -> Bool {
        guard let from, let to, let old = from.scheme?.lowercased(), let new = to.scheme?.lowercased(),
              let a = from.host?.lowercased(), let b = to.host?.lowercased(), a == b else { return false }
        // 本机地址可以一直用 HTTP；HTTPS 不能降回 HTTP。
        guard new == "https" && old == "https" || new == old && new == "http" && isLocal(a) else { return false }
        let usual = new == "https" ? 443 : 80
        return (from.port ?? usual) == (to.port ?? usual)
    }

    private final class SameHostOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(BalanceClient.mayFollow(from: response.url, to: request.url) ? request : nil)
        }
    }
}
