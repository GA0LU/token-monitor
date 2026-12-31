import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 0.7 新增的模板。每个函数只解析一家的返回，字段缺失就报错，不当成 0。
extension BalanceClient {
    static let missing = BalanceFailure("返回里没有余额，接口可能改了格式")

    static func need(_ v: Any?) throws -> Double {
        guard let d = amount(v) else { throw missing }
        return d
    }
    static func one(_ m: Money, _ now: Date) -> BalanceReading { BalanceReading(amounts: [m], observedAt: now) }

    /// 纳秒小数系统解析不了，先去掉小数部分。
    static func isoDate(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return ISO8601DateFormatter().date(from: s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
    }
    static func milliseconds(_ v: Any?) -> Date? { amount(v).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil } }

    static var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    static func monthStart(_ now: Date) -> Date { utc.dateInterval(of: .month, for: now)!.start }

    // MARK: 模型服务商

    static func stepfun(_ o: JSON, _ currency: String, _ now: Date) throws -> BalanceReading {
        one(Money(currency: currency, remaining: try need(o["balance"])), now)
    }

    static func minimax(_ o: JSON, _ now: Date) throws -> BalanceReading {
        guard let currency = o["currency"] as? String, !currency.isEmpty else { throw missing }
        return one(Money(currency: currency, remaining: try need(o["available_amount"])), now)
    }

    static func novita(_ o: JSON, _ now: Date) throws -> BalanceReading {
        one(Money(currency: "USD", remaining: try need(o["availableBalance"]) / 10000), now)
    }

    static func vercel(_ o: JSON, _ now: Date) throws -> BalanceReading {
        var r = one(Money(currency: "USD", remaining: try need(o["balance"])), now)
        if let used = amount(o["total_used"]) { r.spend = [.init("累计已用", used)] }
        return r
    }

    static func fal(_ o: JSON, _ now: Date) throws -> BalanceReading {
        guard let c = o["credits"] as? JSON, let currency = c["currency"] as? String, !currency.isEmpty else { throw missing }
        return one(Money(currency: currency.uppercased(), remaining: try need(c["current_balance"])), now)
    }

    static func venice(_ o: JSON, _ now: Date) throws -> BalanceReading {
        guard let b = o["balances"] as? JSON else { throw missing }
        let diem = amount(b["diem"]).map { left -> Money in
            let total = amount(o["diemEpochAllocation"]) ?? 0
            return Money(currency: "DIEM", remaining: left, total: total > 0 ? total : nil)
        }
        let all = [amount(b["usd"]).map { Money(currency: "USD", remaining: $0) }, diem].compactMap { $0 }
        guard !all.isEmpty else { throw missing }
        return BalanceReading(amounts: all, observedAt: now)
    }

    static func poe(_ o: JSON, _ now: Date) throws -> BalanceReading {
        one(Money(currency: "积分", remaining: try need(o["current_point_balance"])), now)
    }

    static func elevenlabs(_ o: JSON, _ now: Date) throws -> BalanceReading {
        let used = try need(o["character_count"]), total = try need(o["character_limit"])
        var r = one(Money(currency: "字符", remaining: total - used, used: used, total: total), now)
        if let s = amount(o["next_character_count_reset_unix"]), s > 0 {
            let end = Date(timeIntervalSince1970: s)
            // 按月刷新时才知道这一期从哪天开始。
            let start = o["character_refresh_period"] as? String == "monthly_period" ? utc.date(byAdding: .month, value: -1, to: end) : nil
            r.period = BalancePeriod(start: start, end: end, resets: true)
        }
        return r
    }

    /// 单位是美分，充值记为负数，所以剩余要反号。符号是按官方示例推断的。
    static func xai(_ o: JSON, _ now: Date) throws -> BalanceReading {
        let cents = try need((o["total"] as? JSON)?["val"])
        return one(Money(currency: "USD", remaining: cents == 0 ? 0 : -cents / 100), now)
    }

    /// 没有填团队编号时，用密钥自己的信息查。
    func xaiTeam(_ c: ProviderConfig, _ secret: ProviderSecret) async throws -> String {
        var team = c.teamID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if team.isEmpty {
            let info = try await get(c, "/auth/management-keys/validation", secret)
            team = (info["scope"] as? String == "SCOPE_TEAM" ? info["scopeId"] : info["teamId"]) as? String ?? ""
            guard !team.isEmpty else { throw BalanceFailure("没有查到团队编号，请在编辑里填写") }
        }
        guard team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { throw BalanceFailure("团队编号里有不该有的字符") }
        return team
    }

    // MARK: 只能查花费

    private static func monthly(_ currency: String, _ used: Double, _ now: Date, note: String? = nil) -> BalanceReading {
        var r = one(Money(currency: currency, used: used), now)
        r.isMonthly = true; r.note = note
        return r
    }

    /// 依次取每一页，最多 40 页；`next` 返回下一页的参数。
    private func pages(_ load: (String?) async throws -> JSON, next: (JSON) -> String?) async throws -> [JSON] {
        var out: [JSON] = [], cursor: String?
        for _ in 0..<40 {
            let o = try await load(cursor)
            out.append(o)
            guard let n = next(o), !n.isEmpty, n != cursor else { return out }
            cursor = n
        }
        throw BalanceFailure("数据太多，没有读完")
    }
    private static func nextPage(_ o: JSON) -> String? { o["has_more"] as? Bool == true ? o["next_page"] as? String : nil }

    func openaiCosts(_ c: ProviderConfig, _ secret: ProviderSecret, _ now: Date) async throws -> BalanceReading {
        let start = "\(Int(Self.monthStart(now).timeIntervalSince1970))"
        let all = try await pages({ page in
            try await get(c, "/v1/organization/costs", secret, query: [("start_time", start), ("bucket_width", "1d"), ("limit", "31")] + (page.map { [("page", $0)] } ?? []))
        }, next: Self.nextPage)
        var sum = 0.0, currency = "USD"
        for o in all {
            guard let days = o["data"] as? [JSON] else { throw Self.missing }
            for day in days {
                guard let rows = day["results"] as? [JSON] ?? day["result"] as? [JSON] else { throw Self.missing }
                for row in rows {
                    let a = row["amount"] as? JSON
                    sum += try Self.need(a?["value"])
                    if let s = a?["currency"] as? String, !s.isEmpty { currency = s.uppercased() }
                }
            }
        }
        return Self.monthly(currency, sum, now)
    }

    func claudeCosts(_ c: ProviderConfig, _ secret: ProviderSecret, _ now: Date) async throws -> BalanceReading {
        let start = Self.monthStart(now)
        // 接口按小时取整，月初第一个小时没有可查的范围。
        guard now.timeIntervalSince(start) >= 3600 else { throw BalanceFailure("这个月刚开始，一小时后会有数据") }
        let all = try await pages({ page in
            try await get(c, "/v1/organizations/analytics/cost", secret, query: [("starting_at", ISO8601DateFormatter().string(from: start))] + (page.map { [("page", $0)] } ?? []),
                          headers: ["x-api-key": secret.key, "anthropic-version": "2026-10-21", "anthropic-beta": "analytics-usage-cost-2026-08-24"])
        }, next: Self.nextPage)
        var cents = 0.0, rows = 0
        for o in all {
            guard let data = o["data"] as? [JSON] else { throw Self.missing }
            for row in data { cents += try Self.need((row["cost"] as? JSON)?["amount"]); rows += 1 }
        }
        // 没有任何一行可能只是数据还没出来，不能当成花了 0。
        guard rows > 0 else { throw BalanceFailure("这个月还没有花费数据，通常会晚几小时") }
        return Self.monthly("USD", cents / 100, now)
    }

    func together(_ c: ProviderConfig, _ secret: ProviderSecret, _ now: Date) async throws -> BalanceReading {
        let p = Self.utc.dateComponents([.year, .month], from: now), month = String(format: "%04d-%02d", p.year!, p.month!)
        let all = try await pages({ after in
            try await get(c, "/v1/billing/usage", secret, query: [("month", month)] + (after.map { [("after", $0)] } ?? []))
        }, next: { $0["next_cursor"] as? String })
        var sum = 0.0
        for o in all {
            guard let days = o["data"] as? [JSON] else { throw Self.missing }
            for day in days {
                guard let items = day["line_items"] as? [JSON] else { throw Self.missing }
                for i in items { sum += try Self.need(i["cost"]) }
            }
        }
        return Self.monthly("USD", sum, now, note: "统计到昨天")
    }

    static func mistral(_ o: JSON, _ now: Date) throws -> BalanceReading {
        guard let l = o["limits"] as? JSON, let c = l["completion"] as? JSON, let currency = l["currency"] as? String, !currency.isEmpty else { throw missing }
        let used = try need(c["usage"])
        guard c["no_monthly_limit"] as? Bool != true, let cap = amount(c["usage_limit"]) else { return monthly(currency, used, now, note: "套餐外的计费") }
        var r = one(Money(currency: currency, remaining: cap - used, used: used, total: cap), now)
        r.spend = [.init("本月已用", used)]; r.note = "离支出上限"
        return r
    }

    // MARK: 套餐限额

    private static func plan(_ windows: [LimitWindow], _ now: Date) throws -> BalanceReading {
        // 同样长度的只留第一个，并且短的在前。
        var seen = Set<Int>()
        let list = windows.filter { seen.insert($0.minutes).inserted }.sorted { $0.minutes < $1.minutes }
        guard !list.isEmpty else { throw BalanceFailure("返回里没有套餐额度，请确认这个账号有套餐") }
        var r = BalanceReading(amounts: [], observedAt: now)
        r.windows = list
        return r
    }

    static func kimiCode(_ o: JSON, _ now: Date) throws -> BalanceReading {
        // 新格式：已用比例，0 到 1。
        if let u = o["usages"] as? JSON {
            let rows = [("limit_5h", 300), ("limit_7d", 10080), ("limit_month_total", 43200)].compactMap { key, minutes -> LimitWindow? in
                guard let row = u[key] as? JSON, let used = amount(row["used_ratio"]) else { return nil }
                return LimitWindow(minutes: minutes, usedPercent: used * 100, resetsAt: isoDate(row["reset_time"]))
            }
            if !rows.isEmpty { return try plan(rows, now) }
        }
        // 旧格式：上限和已用，数字可能是字符串。
        func window(_ d: JSON, _ minutes: Int) -> LimitWindow? {
            guard let limit = amount(d["limit"]), limit > 0, let used = amount(d["used"]) ?? amount(d["remaining"]).map({ limit - $0 }) else { return nil }
            let reset = ["reset_at", "resetAt", "reset_time", "resetTime"].lazy.compactMap { isoDate(d[$0]) }.first
            return LimitWindow(minutes: minutes, usedPercent: used / limit * 100, resetsAt: reset)
        }
        var rows = [(o["usage"] as? JSON).flatMap { window($0, 10080) }]
        for item in o["limits"] as? [JSON] ?? [] {
            let w = item["window"] as? JSON ?? item
            let unit = w["timeUnit"] as? String ?? ""
            guard let n = amount(w["duration"]) else { continue }
            let minutes = Int(unit.contains("MINUTE") ? n : unit.contains("HOUR") ? n * 60 : unit.contains("DAY") ? n * 1440 : n / 60)
            rows.append(window(item["detail"] as? JSON ?? item, minutes))
        }
        return try plan(rows.compactMap { $0 }, now)
    }

    /// 官方插件只说明 TOKENS_LIMIT 是 5 小时额度。每周额度靠 unit、number 或重置时间判断，都认不出时只写「额度」。
    static func glmPlan(_ o: JSON, _ now: Date) throws -> BalanceReading {
        if o["success"] as? Bool == false || (amount(o["code"]) ?? 200) != 200 {
            let code = Int(amount(o["code"]) ?? 0)
            // 密钥无效时 HTTP 仍是 200。
            throw code == 401 || code == 403 ? httpFailure(code, hint: ProviderKind.glmPlan.info.keyHint)! : BalanceFailure("服务商没有返回额度，请确认这个账号有 GLM Coding Plan")
        }
        guard let limits = (o["data"] as? JSON)?["limits"] as? [JSON] else { throw missing }
        let tokens = limits.filter { $0["type"] as? String == "TOKENS_LIMIT" }
        return try plan(try tokens.map { t in
            let reset = milliseconds(t["nextResetTime"]), number = Int(amount(t["number"]) ?? 0)
            let minutes: Int
            switch Int(amount(t["unit"]) ?? 0) {
            case 3 where number > 0: minutes = number * 60
            case 6 where number > 0: minutes = number * 10080
            default:
                if let reset { minutes = reset.timeIntervalSince(now) > 5 * 3600 + 60 ? 10080 : tokens.count == 1 ? 300 : 0 }
                else { minutes = tokens.count == 1 ? 300 : 0 }
            }
            return LimitWindow(minutes: minutes, usedPercent: try need(t["percentage"]), resetsAt: reset)
        }, now)
    }

    static func minimaxPlan(_ o: JSON, _ now: Date) throws -> BalanceReading {
        switch amount((o["base_resp"] as? JSON)?["status_code"]) {
        case 0: break
        case 1016, 1004: throw httpFailure(401, hint: ProviderKind.minimaxPlan.info.keyHint)!
        case 1003: throw httpFailure(403, hint: ProviderKind.minimaxPlan.info.keyHint)!
        default: throw BalanceFailure("服务商没有返回额度")
        }
        let rows = o["model_remains"] as? [JSON] ?? []
        guard let m = rows.first(where: { $0["model_name"] as? String == "general" }) ?? rows.first else { throw BalanceFailure("返回里没有套餐额度，请确认这个账号有套餐") }
        var windows: [LimitWindow] = [], unlimited = 0
        for (prefix, end, minutes) in [("current_interval", "end_time", 300), ("current_weekly", "weekly_end_time", 10080)] {
            if amount(m[prefix + "_status"]) == 3 { unlimited += 1; continue }
            guard let s = m[prefix + "_used_percent"] as? String, let used = amount(s.replacingOccurrences(of: "%", with: "")) else { throw missing }
            windows.append(LimitWindow(minutes: minutes, usedPercent: used, resetsAt: milliseconds(m[end])))
        }
        if unlimited == 2 { var r = BalanceReading(amounts: [], observedAt: now); r.isUnlimited = true; return r }
        return try plan(windows, now)
    }

    static func stepPlan(_ o: JSON, _ now: Date) throws -> BalanceReading {
        guard let q = o["quota"] as? JSON, let buckets = q["credit_buckets"] as? [JSON] else { throw missing }
        guard !buckets.isEmpty else { throw BalanceFailure("返回里没有套餐额度，请确认这个账号有 Step Plan") }
        let left = try buckets.reduce(0) { $0 + (try need($1["remaining"])) }, total = try buckets.reduce(0) { $0 + (try need($1["total"])) }
        var r = one(Money(currency: "Credit", remaining: left, total: total), now)
        r.isBlocked = q["allowed"] as? Bool == false
        // 有几份额度时，写最先到时间的那一份。
        r.period = buckets.compactMap { b in
            milliseconds(b["resets_at_ms"]).map { BalancePeriod(end: $0, resets: true) } ?? milliseconds(b["expires_at_ms"]).map { BalancePeriod(end: $0, resets: false) }
        }.min { $0.end < $1.end }
        return r
    }

    // MARK: 中转站和网关

    /// 站点网址：去掉末尾的 / 和 /v1，没写 https:// 时补上。
    public static func siteURL(_ s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, !t.contains("://") { t = "https://" + t }
        while t.hasSuffix("/") || t.lowercased().hasSuffix("/v1") { t.removeLast(t.hasSuffix("/") ? 1 : 3) }
        guard let u = customURL(t), u.query == nil else { return nil }
        return u
    }

    func newapi(_ c: ProviderConfig, _ secret: ProviderSecret, _ now: Date) async throws -> BalanceReading {
        do {
            let o = try await site(c, "/api/usage/token", secret)
            if let r = try Self.newapiToken(o, c, now) { return r }
        } catch let f as BalanceFailure where f.status == 404 || f.isUnreadable {}
        // 旧版没有上面的接口，改用兼容 OpenAI 的账单接口。
        let limit = try await site(c, "/v1/dashboard/billing/subscription", secret), usage = try await site(c, "/v1/dashboard/billing/usage", secret)
        return try Self.newapiBilling(limit, usage, c, now)
    }

    static func newapiToken(_ o: JSON, _ c: ProviderConfig, _ now: Date) throws -> BalanceReading? {
        if o["success"] as? Bool == false { throw BalanceFailure("站点不认识这个令牌，请检查网址和令牌", needsKey: true) }
        guard let d = o["data"] as? JSON else { return nil }
        let unit = c.quotaPerUnit ?? 500_000
        guard unit > 0 else { throw BalanceFailure("换算倍数要大于 0") }
        let used = amount(d["total_used"]).map { $0 / unit }
        var r: BalanceReading
        if d["unlimited_quota"] as? Bool == true {
            r = one(Money(currency: c.currency, used: used), now); r.isUnlimited = true
            if let used { r.spend = [.init("累计已用", used)] }
        } else {
            r = one(Money(currency: c.currency, remaining: try need(d["total_available"]) / unit, used: used, total: amount(d["total_granted"]).flatMap { $0 > 0 ? $0 / unit : nil }), now)
        }
        if let s = amount(d["expires_at"]), s > 0 { r.period = BalancePeriod(end: Date(timeIntervalSince1970: s), resets: false) }
        return r
    }

    static func newapiBilling(_ limit: JSON, _ usage: JSON, _ c: ProviderConfig, _ now: Date) throws -> BalanceReading {
        if limit["error"] != nil || usage["error"] != nil { throw BalanceFailure("站点不认识这个令牌，请检查网址和令牌", needsKey: true) }
        let total = try need(limit["hard_limit_usd"]), used = try need(usage["total_usage"]) / 100
        // 不限额的令牌会返回一亿。
        if total >= 100_000_000 {
            var r = one(Money(currency: c.currency, used: used), now); r.isUnlimited = true; r.spend = [.init("累计已用", used)]
            return r
        }
        return one(Money(currency: c.currency, remaining: total - used, used: used, total: total > 0 ? total : nil), now)
    }

    static func litellm(_ o: JSON, _ now: Date) throws -> BalanceReading {
        guard let i = o["info"] as? JSON else { throw missing }
        let used = try need(i["spend"])
        guard let budget = amount(i["max_budget"]) else {
            var r = one(Money(currency: "USD", used: used), now); r.note = "没有设预算"
            return r
        }
        var r = one(Money(currency: "USD", remaining: budget - used, used: used, total: budget > 0 ? budget : nil), now)
        if let end = isoDate(i["budget_reset_at"]) { r.period = BalancePeriod(end: end, resets: true) }
        return r
    }
}
