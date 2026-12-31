import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 可以绑定的账号。都是官方的账单接口，密钥由用户在各家控制台创建。
public enum AccountKind: String, CaseIterable, Identifiable, Sendable {
    case anthropicAdmin, openaiAdmin, xaiManagement
    public var id: String { rawValue }
    public var vendor: Vendor {
        switch self {
        case .anthropicAdmin: return .claude
        case .openaiAdmin: return .openai
        case .xaiManagement: return .grok
        }
    }
    public var title: String {
        switch self {
        case .anthropicAdmin: return "Claude API 管理密钥"
        case .openaiAdmin: return "OpenAI API 管理密钥"
        case .xaiManagement: return "xAI 管理密钥"
        }
    }
    public var help: String {
        switch self {
        case .anthropicAdmin: return "以 sk-ant-admin 开头。需要在 Claude Console 里先建立组织，个人账号不能创建。数据通常延迟 4 小时以内，最长 24 小时。"
        case .openaiAdmin: return "以 sk-admin 开头，由组织所有者创建。只包含 API 用量，不包含 ChatGPT 订阅。"
        case .xaiManagement: return "在 xAI 控制台的 Management Keys 创建，需要绑定到团队。只包含 API 用量，不包含 SuperGrok 订阅。"
        }
    }
    public var consoleURL: URL {
        switch self {
        case .anthropicAdmin: return URL(string: "https://platform.claude.com/settings/admin-keys")!
        case .openaiAdmin: return URL(string: "https://platform.openai.com/settings/organization/admin-keys")!
        case .xaiManagement: return URL(string: "https://console.x.ai")!
        }
    }
}

public protocol CredentialStore: Sendable {
    func secret(for kind: AccountKind) throws -> String?
}

public struct NoCredentials: CredentialStore {
    public init() {}
    public func secret(for kind: AccountKind) -> String? { nil }
}

public typealias HTTPFetch = @Sendable (URLRequest) async throws -> (Data, Int)

public enum AccountError: LocalizedError, Equatable {
    case http(Int), format, notTeamKey
    public var errorDescription: String? {
        switch self {
        case .http(401), .http(403): return "密钥无效或没有查看用量的权限"
        case .http(429): return "请求过于频繁，稍后自动重试"
        case .http(let c): return "接口返回错误 \(c)"
        case .format: return "接口返回的格式无法识别"
        case .notTeamKey: return "这个密钥没有绑定到团队，无法查询账单"
        }
    }
}

public struct AccountClient: Sendable {
    let fetch: HTTPFetch
    public init(fetch: @escaping HTTPFetch = AccountClient.live) { self.fetch = fetch }

    /// 和余额查询共用：不存 cookie，不跟随跨主机跳转。
    public static let live: HTTPFetch = BalanceClient.live

    public func read(_ kind: AccountKind, key: String, now: Date = Date()) async throws -> AccountReading {
        switch kind {
        case .anthropicAdmin: return try await anthropic(key, now)
        case .openaiAdmin: return try await openai(key, now)
        case .xaiManagement: return try await xai(key, now)
        }
    }

    private static var utc: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }
    static func monthStart(_ now: Date) -> Date { utc.dateInterval(of: .month, for: now)!.start }

    private func json(_ url: String, query: [(String, String)] = [], headers: [String: String], body: JSON? = nil) async throws -> JSON {
        var parts = URLComponents(string: url)!
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        var request = URLRequest(url: parts.url!)
        request.setValue("TokenMonitor/0.1", forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, status) = try await fetch(request)
        guard (200..<300).contains(status) else { throw AccountError.http(status) }
        guard let object = Parse.object(data) else { throw AccountError.format }
        return object
    }

    // MARK: Anthropic — Usage and Cost Analytics API（beta）

    private func anthropic(_ key: String, _ now: Date) async throws -> AccountReading {
        let headers = ["x-api-key": key, "anthropic-version": "2026-10-21", "anthropic-beta": "analytics-usage-cost-2026-08-24"]
        let query = [("starting_at", ISO8601DateFormatter().string(from: Self.monthStart(now)))]
        let base = "https://api.anthropic.com/v1/organizations/analytics/"
        let cost = try await json(base + "cost", query: query, headers: headers)
        let usage = try await json(base + "usage", query: query, headers: headers)
        guard let costRows = cost["data"] as? [JSON], let usageRows = usage["data"] as? [JSON] else { throw AccountError.format }
        // 金额单位是美分。没有数据行可能只是还没更新，不能当成 0。
        let cents = costRows.compactMap { Parse.double(($0["cost"] as? JSON)?["amount"]) }
        let tokens = usageRows.compactMap { ($0["usage"] as? JSON)?["total_tokens"] }.map(Parse.int)
        return AccountReading(monthCostUSD: cents.isEmpty ? nil : cents.reduce(0, +) / 100,
                              monthTokens: tokens.isEmpty ? nil : tokens.reduce(0, +),
                              dataAsOf: Parse.date(cost["data_refreshed_at"]))
    }

    // MARK: OpenAI — organization costs / usage

    private func openai(_ key: String, _ now: Date) async throws -> AccountReading {
        let start = "\(Int(Self.monthStart(now).timeIntervalSince1970))"
        func results(_ path: String) async throws -> [JSON] {
            var out: [JSON] = [], page: String?
            repeat {
                var query = [("start_time", start), ("bucket_width", "1d"), ("limit", "31")]
                if let page { query.append(("page", page)) }
                let r = try await json("https://api.openai.com/v1/organization/" + path, query: query,
                                       headers: ["Authorization": "Bearer \(key)"])
                guard let buckets = r["data"] as? [JSON] else { throw AccountError.format }
                // 官方文档的字段表写 result，示例写 results。
                for b in buckets { out += (b["results"] as? [JSON]) ?? (b["result"] as? [JSON]) ?? [] }
                let next = r["has_more"] as? Bool == true ? r["next_page"] as? String : nil
                page = next == page ? nil : next
            } while page != nil
            return out
        }
        let costs = try await results("costs")
        let usage = try await results("usage/completions")
        return AccountReading(
            monthCostUSD: costs.compactMap { Parse.double(($0["amount"] as? JSON)?["value"]) }.reduce(0, +),
            monthTokens: usage.map { Parse.int($0["input_tokens"]) + Parse.int($0["output_tokens"]) }.reduce(0, +),
            dataAsOf: now)
    }

    // MARK: xAI — Management API

    private func xai(_ key: String, _ now: Date) async throws -> AccountReading {
        let host = "https://management-api.x.ai", headers = ["Authorization": "Bearer \(key)"]
        let info = try await json(host + "/auth/management-keys/validation", headers: headers)
        let team = info["scope"] as? String == "SCOPE_TEAM" ? info["scopeId"] as? String : info["teamId"] as? String
        guard let team, !team.isEmpty,
              team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { throw AccountError.notTeamKey }

        let base = host + "/v1/billing/teams/\(team)"
        let balance = try await json(base + "/prepaid/balance", headers: headers)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let usage = try await json(base + "/usage", headers: headers, body: ["analyticsRequest": [
            "timeRange": ["startTime": f.string(from: Self.monthStart(now)), "endTime": f.string(from: now), "timezone": "Etc/UTC"],
            "timeUnit": "TIME_UNIT_DAY",
            "values": [["name": "usd", "aggregation": "AGGREGATION_SUM"]],
            "groupBy": [String](), "filters": [String](),
        ] as JSON])
        guard let series = usage["timeSeries"] as? [JSON] else { throw AccountError.format }
        let spent = series.flatMap { $0["dataPoints"] as? [JSON] ?? [] }
            .flatMap { point -> [Any] in point["values"] as? [Any] ?? [] }.compactMap(Parse.double).reduce(0, +)
        // 官方示例里充值 $10 显示为 -1000 美分，即负数代表可用余额。这是根据示例的推断。
        let cents = Parse.double((balance["total"] as? JSON)?["val"])
        return AccountReading(monthCostUSD: spent, balanceUSD: cents.map { $0 == 0 ? 0 : -$0 / 100 }, dataAsOf: now)
    }
}
