import Foundation

/// 自定义服务商的模板。
public enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    // 名称会写进用户的设置文件，已有的不能改。
    case deepseek, kimi, siliconflow, openrouter, stepfun, minimax, novita, vercel, fal, venice, poe, elevenlabs, xai
    case openaiCosts, claudeCosts, mistral, together
    case kimiCode, glmPlan, minimaxPlan, stepPlan
    case aliyun, tencent, volcengine
    case newapi, litellm
    case custom, manual
    public var id: String { rawValue }
}

/// 同一家有国内站和国际站时，两边账号和币种都不同。
public enum ProviderRegion: String, Codable, CaseIterable, Sendable { case china, global }

/// 自定义接口。只取数字，不运行脚本。
public struct CustomAPI: Codable, Equatable, Sendable {
    public var url = ""
    public var header = "Authorization"
    public var prefix = "Bearer "
    public var remainingPath: String?
    public var usedPath: String?
    public var totalPath: String?
    /// 接口以分等为单位时用来换算。
    public var multiplier = 1.0
    public init() {}
}

/// 用户自己记的数字，不联网。
public struct ManualRecord: Codable, Equatable, Sendable {
    public var remaining: Double
    public var total: Double?
    /// 到期或重置的日期。
    public var endsAt: Date?
    public var resets = false
    /// 上次改数字的时间。
    public var updatedAt: Date
    /// 定下这个日期的时间，倒计时条从这里开始算。
    public var startedAt: Date
    public init(remaining: Double, total: Double? = nil, endsAt: Date? = nil, resets: Bool = false, updatedAt: Date, startedAt: Date? = nil) {
        self.remaining = remaining; self.total = total; self.endsAt = endsAt; self.resets = resets
        self.updatedAt = updatedAt; self.startedAt = startedAt ?? updatedAt
    }
}

/// 一个账号的设置。不含密钥，密钥只在钥匙串里。
public struct ProviderConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: ProviderKind
    public var name: String
    public var region: ProviderRegion = .china
    /// 接口没有说明币种时由用户选。
    public var currency = "CNY"
    /// 余额低于它时变橙色。
    public var lowLine: Double?
    /// 用户自己填的总额，有它才画进度条。
    public var fullAmount: Double?
    public var showsInMenu = true
    public var showsInWidget = true
    public var custom = CustomAPI()
    // 以下是 0.7 新增的，旧设置里没有，所以都可以为空。
    /// 中转站和网关的网址。
    public var site: String?
    /// 中转站里多少额度等于 1 个货币单位。
    public var quotaPerUnit: Double?
    /// xAI 的团队编号。
    public var teamID: String?
    /// 官网链接，卡片上可以点开。
    public var website: String?
    public var icon: String?
    /// 没有图标时首字的颜色，见 `ProviderTint`。
    public var tint: String?
    /// 自定义接口不需要密钥。
    public var isKeyless: Bool?
    public var manual: ManualRecord?

    public init(id: UUID = UUID(), kind: ProviderKind, name: String) {
        self.id = id; self.kind = kind; self.name = name
        icon = kind.info.icon
        if kind == .newapi { currency = "USD" }
        lowLine = usualLowLine
    }

    /// 新添加时默认的提醒线，按币种取，用户可以改或清空。只能查花费和按比例显示的没有。
    public var usualLowLine: Double? {
        if kind.info.isSpendOnly || kind.group == .plans || [.custom, .manual, .poe, .elevenlabs].contains(kind) { return nil }
        let c = currencyIsChosen ? currency : region == .china && kind.info.china != nil ? "CNY" : kind == .deepseek ? "CNY" : "USD"
        switch c { case "CNY", "HKD": return 10; case "JPY": return 300; default: return 2 }
    }

    /// 只有一个站点的服务商不看 `region`。
    public var siteInfo: ProviderInfo.Site? {
        let i = kind.info
        return region == .china ? i.china ?? i.global : i.global ?? i.china
    }
    /// 密钥会发往的主机。
    public var host: String? {
        switch kind {
        case .custom: return BalanceClient.customURL(custom.url)?.host?.lowercased()
        case .newapi, .litellm: return BalanceClient.siteURL(site ?? "")?.host?.lowercased()
        case .manual: return nil
        default: return siteInfo?.host
        }
    }
    /// 密钥发往哪里，包括协议和端口。变了就不能沿用已保存的密钥。
    public var origin: String? {
        guard let u = kind == .custom ? BalanceClient.customURL(custom.url) : [.newapi, .litellm].contains(kind) ? BalanceClient.siteURL(site ?? "") : nil else { return host }
        let scheme = u.scheme?.lowercased() ?? "https"
        return "\(scheme)://\(u.host?.lowercased() ?? ""):\(u.port ?? (scheme == "http" ? 80 : 443))"
    }
    /// 改了这些内容就要重新测试才能保存。
    public var connection: [String] {
        [kind.rawValue, host ?? "", kind == .custom ? custom.url : "", custom.header, custom.prefix, custom.remainingPath ?? "",
         custom.usedPath ?? "", custom.totalPath ?? "", String(custom.multiplier), currencyIsChosen ? currency : "",
         site ?? "", quotaPerUnit.map { String($0) } ?? "", teamID ?? "", isKeyless == true ? "keyless" : ""]
    }
    public var hasRegions: Bool { kind.info.china != nil && kind.info.global != nil }
    public var currencyIsChosen: Bool { [.siliconflow, .stepfun, .newapi, .custom, .manual].contains(kind) }
}

public struct ProviderSecret: Codable, Equatable, Sendable {
    public var key: String
    /// 只有云账号用：AccessKey ID。
    public var keyID: String?
    public init(key: String, keyID: String? = nil) { self.key = key; self.keyID = keyID }
}

public struct Money: Codable, Equatable, Sendable {
    public var currency: String
    public var remaining: Double?
    public var used: Double?
    public var total: Double?
    public init(currency: String, remaining: Double? = nil, used: Double? = nil, total: Double? = nil) {
        self.currency = currency; self.remaining = remaining; self.used = used; self.total = total
    }
}

/// 一次查询的结果。多个币种分开放，从不相加。
public struct BalanceReading: Codable, Equatable, Sendable {
    public struct Spend: Codable, Equatable, Sendable {
        public var label: String, amount: Double
        public init(_ label: String, _ amount: Double) { self.label = label; self.amount = amount }
    }
    public var amounts: [Money]
    /// 接口直接给出的花费，币种同第一项。
    public var spend: [Spend] = []
    public var isUnlimited = false
    /// 服务商说明余额已不够调用。
    public var isBlocked = false
    public var observedAt: Date
    // 以下是 0.7 新增的，旧快照里没有。
    /// 套餐限额的各个窗口。
    public var windows: [LimitWindow]?
    /// 这笔额度什么时候重置或到期。
    public var period: BalancePeriod?
    /// 数字只统计当月花费。
    public var isMonthly: Bool?
    /// 数字的范围，例如「统计到昨天」。
    public var note: String?
    public init(amounts: [Money], observedAt: Date) { self.amounts = amounts; self.observedAt = observedAt }
    public var main: Money? { amounts.first }
}

public struct BalancePeriod: Codable, Equatable, Sendable {
    /// 不知道从哪天开始时不画倒计时条，只写文字。
    public var start: Date?
    public var end: Date
    /// true 是重置，false 是到期。
    public var resets: Bool
    public init(start: Date? = nil, end: Date, resets: Bool) { self.start = start; self.end = end; self.resets = resets }

    /// 借用额度窗口来画条和算时间。
    public var window: LimitWindow {
        LimitWindow(minutes: start.map { max(Int(end.timeIntervalSince($0) / 60), 0) } ?? 0, usedPercent: 1, resetsAt: end)
    }
    public func text(at now: Date) -> String {
        guard end > now else { return resets ? "已重置，等待新数据" : "已到期" }
        return LimitWindow.duration(until: end, now: now) + (resets ? "后重置" : "后到期")
    }
}

/// 界面用的一项：设置里的名字、最近一次成功的数字，以及这次为什么没读到。
public struct ProviderBalance: Codable, Equatable, Identifiable, Sendable {
    public enum Level: Sendable { case normal, low, empty }
    public var id: UUID
    public var kind: ProviderKind
    public var name: String
    public var reading: BalanceReading?
    public var error: String?
    public var needsKey = false
    /// 按余额下降估算的花费；接口自己给出花费时没有。
    public var estimate: SpendEstimate?
    public var lowLine: Double?
    public var fullAmount: Double?
    public var showsInMenu: Bool
    public var showsInWidget: Bool
    // 以下是 0.7 新增的，旧快照里没有。
    public var website: String?
    public var icon: String?
    public var tint: String?
    public var manual: ManualRecord?

    public init(config c: ProviderConfig, reading: BalanceReading? = nil, error: String? = nil, estimate: SpendEstimate? = nil) {
        id = c.id; kind = c.kind; name = c.name; self.reading = reading; self.error = error; self.estimate = estimate
        lowLine = c.lowLine; fullAmount = c.fullAmount; showsInMenu = c.showsInMenu; showsInWidget = c.showsInWidget
        website = c.website; icon = c.icon ?? c.kind.info.icon; tint = c.tint; manual = c.manual
    }

    public var level: Level {
        guard let r = reading, !r.isUnlimited else { return .normal }
        if r.isBlocked { return .empty }
        guard let left = r.main?.remaining else { return .normal }
        return left <= 0 ? .empty : lowLine.map { left < $0 } ?? false ? .low : .normal
    }
    /// 只有知道总额时才有进度。
    public var fraction: Double? {
        guard let m = reading?.main, let left = m.remaining, let total = m.total ?? fullAmount, total > 0 else { return nil }
        return min(max(left / total, 0), 1)
    }
    /// 套餐里最紧张的窗口；都重置过了就没有有效数字。
    public func tightestWindow(at now: Date) -> LimitWindow? {
        reading?.windows?.filter { !$0.isExpired(at: now) }.min { $0.remainingPercent < $1.remainingPercent }
    }
    /// 「¥86.20」；没有余额但有已用时返回已用。
    public var amountText: String? {
        guard let r = reading else { return nil }
        if r.isUnlimited { return "无上限" }
        guard let m = r.main else { return nil }
        return (m.remaining ?? m.used).map { Format.money($0, m.currency) }
    }
    public func amountLabel(at now: Date) -> String {
        guard let r = reading, r.main?.remaining == nil, !r.isUnlimited else { return "剩余" }
        guard r.isMonthly == true else { return "已用" }
        // 跨月后还没读到新数字，不能把上个月的写成本月。
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        return utc.isDate(r.observedAt, equalTo: now, toGranularity: .month) ? "本月已用" : "\(utc.component(.month, from: r.observedAt)) 月已用"
    }
    /// 手动记录的来历：多久以前填的，是否可能过时。
    public func manualText(at now: Date, calendar: Calendar = .current) -> (text: String, isOld: Bool)? {
        guard let m = manual else { return nil }
        if let end = m.endsAt, end <= now { return (m.resets ? "已到重置时间，请更新" : "已到期，请更新", true) }
        let days = max(calendar.dateComponents([.day], from: calendar.startOfDay(for: m.updatedAt), to: calendar.startOfDay(for: now)).day ?? 0, 0)
        return ("手动填写 · " + (days == 0 ? "今天更新" : "\(days) 天前更新") + (days >= 7 ? "，可能已过时" : ""), days >= 7)
    }
    /// 今天的花费，说明是接口给的还是估算的。
    public func spendText(at now: Date, calendar: Calendar = .current) -> String? {
        guard let r = reading, let currency = r.main?.currency else { return nil }
        if let s = r.spend.first { return "\(s.label) \(Format.money(s.amount, currency))" }
        guard let e = estimate else { return nil }
        if calendar.isDate(e.since, inSameDayAs: now) {
            return "\(e.since.formatted(date: .omitted, time: .shortened)) 起约花 \(Format.money(e.today, currency))"
        }
        return "今天约花 \(Format.money(e.today, currency))"
    }
    /// 较长一段时间的花费；记录不满 7 天时写明从哪天算起。
    public func weekText(at now: Date, calendar: Calendar = .current) -> String? {
        guard let r = reading, let currency = r.main?.currency else { return nil }
        if r.spend.count > 1 { return "\(r.spend[1].label) \(Format.money(r.spend[1].amount, currency))" }
        guard let e = estimate, !calendar.isDate(e.since, inSameDayAs: now) else { return nil }
        let full = e.since <= calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now))!
        return (full ? "近 7 天约花 " : "\(e.since.formatted(.dateTime.month().day())) 起约花 ") + Format.money(e.last7Days, currency)
    }
}

extension Format {
    public static func money(_ v: Double, _ currency: String) -> String {
        let known = ["CNY": "¥", "USD": "$", "EUR": "€", "GBP": "£", "HKD": "HK$", "JPY": "JP¥"][currency]
        // 三个大写字母当作货币代码，其他是「积分」「次」这样的单位，写在数字后面。
        let isUnit = known == nil && currency.range(of: "^[A-Z]{3}$", options: .regularExpression) == nil
        let symbol = known ?? (isUnit ? "" : currency + " ")
        // 不足一分的花费不能显示成 0。
        let digits = currency == "JPY" || isUnit && v == v.rounded() ? 0 : v != 0 && abs(v) < 0.01 ? 4 : 2
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.numberStyle = .decimal
        f.usesGroupingSeparator = true; f.groupingSeparator = ","; f.groupingSize = 3
        f.minimumFractionDigits = digits; f.maximumFractionDigits = digits
        return (v < 0 ? "-" : "") + symbol + (f.string(from: abs(v) as NSNumber) ?? "\(abs(v))") + (isUnit && !currency.isEmpty ? " " + currency : "")
    }
}

// MARK: 花费估算

public struct SpendEstimate: Codable, Equatable, Sendable {
    /// 第一次记录的时间。不满一天时要写明从什么时候算起。
    public var since: Date
    public var today: Double
    public var last7Days: Double
    public init(since: Date, today: Double, last7Days: Double) { self.since = since; self.today = today; self.last7Days = last7Days }
}

/// 只记余额变化，不记接口原文。下降算花费，上升算充值，不计入。
public struct SpendLedger: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var currency: String
        var since: Date
        var last: Double
        /// 每天开始时间 → 当天花费。
        var days: [Date: Double] = [:]
    }
    var entries: [UUID: Entry] = [:]
    public init() {}

    public mutating func record(_ id: UUID, _ money: Money, at now: Date, calendar: Calendar) {
        guard let left = money.remaining, left.isFinite else { return }
        guard var e = entries[id], e.currency == money.currency else {
            entries[id] = Entry(currency: money.currency, since: now, last: left); return
        }
        let day = calendar.startOfDay(for: now)
        if e.last - left > 1e-9 { e.days[day, default: 0] += e.last - left }
        e.last = left
        let oldest = calendar.date(byAdding: .day, value: -7, to: day)!
        e.days = e.days.filter { $0.key >= oldest }
        entries[id] = e
    }

    public func estimate(_ id: UUID, at now: Date, calendar: Calendar) -> SpendEstimate? {
        guard let e = entries[id] else { return nil }
        let day = calendar.startOfDay(for: now), week = calendar.date(byAdding: .day, value: -6, to: day)!
        return SpendEstimate(since: e.since, today: e.days[day] ?? 0, last7Days: e.days.filter { $0.key >= week }.values.reduce(0, +))
    }

    public mutating func keep(_ ids: Set<UUID>) { entries = entries.filter { ids.contains($0.key) } }
}
