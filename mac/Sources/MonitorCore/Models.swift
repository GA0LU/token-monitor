import Foundation

public enum Vendor: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude, openai, gemini, grok
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .claude: return "Claude"
        case .openai: return "OpenAI"
        case .gemini: return "Gemini"
        case .grok: return "Grok"
        }
    }
}

/// `input` 不含缓存部分，四项相加就是总量，各家日志在解析时统一成这个口径。
public struct TokenCount: Codable, Equatable, Sendable {
    public var input, cacheRead, cacheWrite, output: Int
    public init(input: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, output: Int = 0) {
        self.input = input; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.output = output
    }
    public var total: Int { input + cacheRead + cacheWrite + output }
    public static func + (a: Self, b: Self) -> Self {
        .init(input: a.input + b.input, cacheRead: a.cacheRead + b.cacheRead,
              cacheWrite: a.cacheWrite + b.cacheWrite, output: a.output + b.output)
    }
}

/// 订阅额度窗口，例如 5 小时或 7 天。
public struct LimitWindow: Codable, Equatable, Sendable {
    public var minutes: Int
    public var usedPercent: Double
    public var resetsAt: Date?
    /// 重置时间是推算的，界面要标「约」。
    public var resetIsEstimated: Bool?
    public init(minutes: Int, usedPercent: Double, resetsAt: Date?, resetIsEstimated: Bool? = nil) {
        self.minutes = minutes; self.usedPercent = usedPercent; self.resetsAt = resetsAt; self.resetIsEstimated = resetIsEstimated
    }
    /// 各家接口给的都是已用，界面一律显示剩余。
    public var remainingPercent: Double { 100 - min(max(usedPercent, 0), 100) }
    /// 窗口已重置时没有有效数字，返回 nil。
    public func remainingText(at now: Date) -> String? { isExpired(at: now) ? nil : "剩余 \(Int(remainingPercent.rounded()))%" }
    public var label: String {
        if minutes <= 0 { return "额度" }
        if minutes % 1440 == 0 { return "\(minutes / 1440) 天" }
        if minutes % 60 == 0 { return "\(minutes / 60) 小时" }
        return "\(minutes) 分钟"
    }
    /// 窗口已重置：旧百分比不再有效，也不能当成 0。
    public func isExpired(at now: Date) -> Bool { resetsAt.map { $0 <= now } ?? false }
}

public struct LimitReading: Codable, Equatable, Sendable {
    public var windows: [LimitWindow]
    public var observedAt: Date
    public var source: String
    public init(windows: [LimitWindow], observedAt: Date, source: String) {
        self.windows = windows; self.observedAt = observedAt; self.source = source
    }
}

/// 官方账单接口返回的数字，nil 表示接口没有给出。
public struct AccountReading: Codable, Equatable, Sendable {
    public var monthCostUSD: Double?
    public var monthTokens: Int?
    public var balanceUSD: Double?
    public var dataAsOf: Date?
    public init(monthCostUSD: Double? = nil, monthTokens: Int? = nil, balanceUSD: Double? = nil, dataAsOf: Date? = nil) {
        self.monthCostUSD = monthCostUSD; self.monthTokens = monthTokens
        self.balanceUSD = balanceUSD; self.dataAsOf = dataAsOf
    }
}

public enum SetupStep: String, Codable, Sendable {
    case signIn, install, grantAccess, chooseSource, retry
}

/// Gemini 额度的三种读取方式，由用户选择。
public enum GeminiSource: String, Codable, CaseIterable, Sendable {
    case antigravity, web, chrome
}

public struct SourceStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case ok, missing, needsSetup, unavailable, error }
    public var name: String
    public var state: State
    public var message: String
    /// 用户现在能做的一步，界面据此显示按钮。
    public var step: SetupStep?
    public init(_ name: String, _ state: State, _ message: String, step: SetupStep? = nil) {
        self.name = name; self.state = state; self.message = message; self.step = step
    }
}

public struct ModelUsage: Codable, Equatable, Sendable {
    public var model: String
    public var tokens: Int
}

public struct VendorUsage: Codable, Equatable, Identifiable, Sendable {
    public var vendor: Vendor
    public var limits: LimitReading?
    /// nil 表示没有本机数据，与「今天用了 0」不同。
    public var today: TokenCount?
    public var last7Days: TokenCount?
    public var models: [ModelUsage] = []
    public var account: AccountReading?
    public var statuses: [SourceStatus] = []
    public var id: String { vendor.rawValue }
    public init(vendor: Vendor) { self.vendor = vendor }
    public var hasData: Bool { limits != nil || last7Days != nil || account != nil }
}

public struct UsageSnapshot: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var vendors: [VendorUsage]
    /// 自定义服务商的余额，按用户排的顺序。旧快照里没有。
    public var balances: [ProviderBalance]?
    public init(generatedAt: Date, vendors: [VendorUsage], balances: [ProviderBalance]? = nil) {
        self.generatedAt = generatedAt; self.vendors = vendors; self.balances = balances
    }
}

public enum Format {
    public static func tokens(_ n: Int) -> String {
        switch n {
        case ..<1_000: return "\(n)"
        case ..<1_000_000: return String(format: "%.1fK", Double(n) / 1_000)
        case ..<1_000_000_000: return String(format: "%.1fM", Double(n) / 1_000_000)
        default: return String(format: "%.2fB", Double(n) / 1_000_000_000)
        }
    }
    public static func usd(_ v: Double) -> String { String(format: "$%.2f", v) }
}
