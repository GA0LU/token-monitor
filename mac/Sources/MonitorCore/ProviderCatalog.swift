import Foundation

/// 添加页里的分组，按显示顺序排。
public enum ProviderGroup: String, CaseIterable, Identifiable, Sendable {
    case models, plans, clouds, relays, own
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .models: return "模型服务商"
        case .plans: return "套餐限额"
        case .clouds: return "云账号"
        case .relays: return "中转站和网关"
        case .own: return "自己添加"
        }
    }
}

/// 一家服务商的固定资料。查询方法在 `BalanceClient` 里。
public struct ProviderInfo: Sendable {
    /// 密钥只会发往 `host`；`console` 是用户去拿密钥的网页。
    public struct Site: Sendable {
        public var host: String, console: String
        public init(_ host: String, _ console: String) { self.host = host; self.console = console }
    }
    public var group: ProviderGroup
    public var title: String
    /// 搜索用的别名，中英文都有。
    public var aliases: [String]
    public var icon: String?
    /// 添加页里的一行说明：能看到什么。
    public var shows: String
    public var help: String
    public var keyName = "API 密钥"
    /// 密钥被拒绝时补充说明要哪一种。
    public var keyHint: String?
    public var china: Site?
    public var global: Site?
    /// 只能查到花费，查不到余额。
    public var isSpendOnly = false
}

extension ProviderKind {
    public var info: ProviderInfo { ProviderCatalog.info(self) }
    public var title: String { info.title }
    public var group: ProviderGroup { info.group }
    /// 需要 AccessKey 编号和密钥两项。
    public var needsKeyID: Bool { group == .clouds }
}

/// 没有查到公开余额接口的服务，搜得到，但只能手动记录。
public struct ManualPreset: Identifiable, Equatable, Sendable {
    public var name: String, aliases: [String], unit: String, website: String, icon: String?
    public var note = "没有查到公开的余额接口，可以手动记录"
    public var id: String { name }
}

public enum CatalogItem: Identifiable, Equatable, Sendable {
    case kind(ProviderKind), preset(ManualPreset)
    public var id: String {
        switch self { case .kind(let k): return k.rawValue; case .preset(let p): return "manual-" + p.name }
    }
    public var title: String {
        switch self { case .kind(let k): return k.title; case .preset(let p): return p.name }
    }
    public var icon: String? {
        switch self { case .kind(let k): return k.info.icon; case .preset(let p): return p.icon }
    }
    public var shows: String {
        switch self { case .kind(let k): return k.info.shows; case .preset(let p): return p.note }
    }
    var words: [String] {
        switch self {
        case .kind(let k): return [k.title, k.rawValue] + k.info.aliases
        case .preset(let p): return [p.name] + p.aliases
        }
    }
}

public enum ProviderCatalog {
    public static func items(in group: ProviderGroup) -> [CatalogItem] {
        ProviderKind.allCases.filter { $0.group == group }.map(CatalogItem.kind) + (group == .models ? presets.map(CatalogItem.preset) : [])
    }

    /// 忽略大小写、空格和连字符。名字开头就对上的排在前面。
    public static func search(_ text: String) -> [CatalogItem] {
        let q = normal(text)
        guard !q.isEmpty else { return [] }
        let hits = ProviderGroup.allCases.flatMap(items).compactMap { item -> (CatalogItem, Int)? in
            let words = item.words.map(normal)
            if words.contains(where: { $0.hasPrefix(q) }) { return (item, 0) }
            return words.contains { $0.contains(q) } ? (item, 1) : nil
        }
        return hits.filter { $0.1 == 0 }.map(\.0) + hits.filter { $0.1 == 1 }.map(\.0)
    }
    private static func normal(_ s: String) -> String { s.lowercased().filter { !$0.isWhitespace && !"-_.（）()·".contains($0) } }

    public static let presets: [ManualPreset] = [
        .init(name: "Gemini API", aliases: ["Google", "谷歌", "AI Studio", "Vertex"], unit: "USD", website: "https://aistudio.google.com/usage", icon: "gemini-color"),
        .init(name: "DeepInfra", aliases: ["Deep Infra"], unit: "USD", website: "https://deepinfra.com/dash/billing", icon: "deepinfra-color",
              note: "官方没有写明余额接口的单位，先用手动记录"),
        .init(name: "Groq", aliases: ["GroqCloud"], unit: "USD", website: "https://console.groq.com/settings/billing", icon: "groq"),
        .init(name: "Cohere", aliases: ["Command"], unit: "USD", website: "https://dashboard.cohere.com/billing", icon: "cohere-color"),
        .init(name: "Perplexity", aliases: ["pplx", "Sonar"], unit: "USD", website: "https://www.perplexity.ai/account/api", icon: "perplexity-color"),
        .init(name: "百度千帆", aliases: ["Baidu", "Qianfan", "文心一言", "ERNIE", "文心"], unit: "CNY", website: "https://console.bce.baidu.com/billing/", icon: "baiducloud-color"),
        .init(name: "讯飞星火", aliases: ["iFlytek", "Spark", "科大讯飞"], unit: "CNY", website: "https://console.xfyun.cn/", icon: "spark-color"),
        .init(name: "百川", aliases: ["Baichuan", "百川智能"], unit: "CNY", website: "https://platform.baichuan-ai.com/", icon: "baichuan-color"),
        .init(name: "零一万物", aliases: ["Yi", "01.AI", "lingyiwanwu"], unit: "CNY", website: "https://platform.lingyiwanwu.com/", icon: "yi-color"),
        .init(name: "智谱 API 余额", aliases: ["Zhipu", "BigModel", "GLM", "ChatGLM", "Z.ai"], unit: "CNY", website: "https://bigmodel.cn/finance/overview", icon: "zhipu-color"),
        .init(name: "小米 MiMo", aliases: ["Xiaomi", "mimo"], unit: "CNY", website: "https://platform.xiaomimimo.com/", icon: "xiaomimimo"),
    ]

    static func info(_ k: ProviderKind) -> ProviderInfo {
        switch k {
        case .deepseek:
            return .init(group: .models, title: "DeepSeek", aliases: ["深度求索"], icon: "deepseek-color", shows: "账号余额",
                         help: "使用 API 密钥查询账号余额。", global: .init("api.deepseek.com", "https://platform.deepseek.com/api_keys"))
        case .kimi:
            return .init(group: .models, title: "Kimi", aliases: ["Moonshot", "月之暗面"], icon: "kimi-color", shows: "账号余额",
                         help: "使用 API 密钥查询可用余额，包含代金券。",
                         china: .init("api.moonshot.cn", "https://platform.moonshot.cn/console/api-keys"),
                         global: .init("api.moonshot.ai", "https://platform.moonshot.ai/console/api-keys"))
        case .siliconflow:
            return .init(group: .models, title: "硅基流动", aliases: ["SiliconFlow", "SiliconCloud"], icon: "siliconcloud-color", shows: "账号余额，只支持中国站",
                         help: "使用 API 密钥查询总余额，只支持中国站，国际站已停用余额接口。接口没有说明币种，请按你的账号选择。",
                         china: .init("api.siliconflow.cn", "https://cloud.siliconflow.cn/account/ak"))
        case .openrouter:
            return .init(group: .models, title: "OpenRouter", aliases: ["Open Router"], icon: "openrouter-color", shows: "密钥上限或账号余额",
                         help: "普通密钥显示这个密钥自己的剩余上限；管理密钥显示整个账号的余额。",
                         global: .init("openrouter.ai", "https://openrouter.ai/settings/keys"))
        case .stepfun:
            return .init(group: .models, title: "阶跃星辰", aliases: ["StepFun", "Step"], icon: "stepfun-color", shows: "账号余额",
                         help: "使用 API 密钥查询账号余额。接口没有说明币种，请按你的账号选择。",
                         china: .init("api.stepfun.com", "https://platform.stepfun.com/interface-key"),
                         global: .init("api.stepfun.ai", "https://platform.stepfun.ai/interface-key"))
        case .minimax:
            return .init(group: .models, title: "MiniMax", aliases: ["海螺", "Hailuo", "稀宇"], icon: "minimax-color", shows: "按量付费余额",
                         help: "显示按量付费的可用额度，包含代金券和透支额度，不包含套餐。需要管理员密钥（Admin API Key）。",
                         keyName: "管理员密钥", keyHint: "这里要用 MiniMax 的管理员密钥（Admin API Key），普通 API 密钥不行",
                         china: .init("api.minimax.cn", "https://platform.minimax.cn/"), global: .init("api.minimax.io", "https://platform.minimax.io/"))
        case .novita:
            return .init(group: .models, title: "Novita", aliases: ["Novita AI"], icon: "novita-color", shows: "账号余额", help: "使用 API 密钥查询可用余额。",
                         global: .init("api.novita.ai", "https://novita.ai/settings/key-management"))
        case .vercel:
            return .init(group: .models, title: "Vercel AI Gateway", aliases: ["AI Gateway"], icon: "vercel", shows: "账号余额和累计已用",
                         help: "使用 AI Gateway 的 API 密钥查询团队余额，不包含 Token Pass。", global: .init("ai-gateway.vercel.sh", "https://vercel.com/dashboard"))
        case .fal:
            return .init(group: .models, title: "fal", aliases: ["fal.ai"], icon: "fal-color", shows: "账号余额",
                         help: "密钥需要查看账单的权限（billing:usage:read），创建时选 READONLY 或 BILLING 即可。", keyHint: "密钥要有 billing:usage:read 权限，创建时可选 READONLY 或 BILLING",
                         global: .init("api.fal.ai", "https://fal.ai/dashboard/keys"))
        case .venice:
            return .init(group: .models, title: "Venice", aliases: ["Venice AI", "DIEM"], icon: "venice-color", shows: "美元余额或 DIEM", help: "使用 API 密钥查询美元余额；没有美元余额时显示 DIEM。",
                         global: .init("api.venice.ai", "https://venice.ai/settings/api"))
        case .poe:
            return .init(group: .models, title: "Poe", aliases: ["Quora"], icon: "poe-color", shows: "剩余积分", help: "使用 API 密钥查询账号剩余积分。",
                         global: .init("api.poe.com", "https://poe.com/api/keys"))
        case .elevenlabs:
            return .init(group: .models, title: "ElevenLabs", aliases: ["11labs", "Eleven Labs"], icon: "elevenlabs", shows: "本期剩余字符", help: "使用 API 密钥查询订阅里剩余的字符数和重置时间。",
                         keyHint: "密钥要有查看用户信息（user_read）的权限", global: .init("api.elevenlabs.io", "https://elevenlabs.io/app/settings/api-keys"))
        case .xai:
            return .init(group: .models, title: "xAI API", aliases: ["Grok API", "马斯克"], icon: "xai", shows: "预付余额",
                         help: "需要管理密钥（Management Key），和普通 API 密钥不同。团队编号可以不填，会自动查。只包含 API，不包含 SuperGrok 订阅。",
                         keyName: "管理密钥", keyHint: "这里要用 xAI 的管理密钥（Management Key），普通 API 密钥不行",
                         global: .init("management-api.x.ai", "https://console.x.ai"))
        case .openaiCosts:
            return .init(group: .models, title: "OpenAI API", aliases: ["ChatGPT API", "GPT", "Codex"], icon: "openai", shows: "本月已用（查不到余额）",
                         help: "OpenAI 没有余额接口，这里显示组织本月的 API 花费，不包含 ChatGPT 订阅。需要管理密钥，以 sk-admin- 开头，由组织所有者创建。",
                         keyName: "管理密钥", keyHint: "这里要用以 sk-admin- 开头的管理密钥，普通 API 密钥不行",
                         global: .init("api.openai.com", "https://platform.openai.com/settings/organization/admin-keys"), isSpendOnly: true)
        case .claudeCosts:
            return .init(group: .models, title: "Claude API", aliases: ["Anthropic", "克劳德"], icon: "claude-color", shows: "本月已用（查不到余额）",
                         help: "Claude 没有余额接口，这里显示组织本月的 API 花费，不包含 Claude 订阅。需要管理密钥（Admin Key），个人控制台账号不能创建。数据会晚几小时。",
                         keyName: "管理密钥", keyHint: "这里要用 Claude Console 的管理密钥（Admin Key），普通 API 密钥不行",
                         global: .init("api.anthropic.com", "https://platform.claude.com/settings/admin-keys"), isSpendOnly: true)
        case .mistral:
            return .init(group: .models, title: "Mistral", aliases: ["Mistral AI", "Le Chat"], icon: "mistral-color", shows: "本月已用和支出上限",
                         help: "显示本月套餐外计费的金额；设过支出上限时显示还能花多少。需要在管理后台创建的管理密钥（Admin API Key）。",
                         keyName: "管理密钥", keyHint: "这里要用 Mistral 管理后台的 Admin API Key，普通 API 密钥不行",
                         global: .init("api.mistral.ai", "https://admin.mistral.ai/"), isSpendOnly: true)
        case .together:
            return .init(group: .models, title: "Together", aliases: ["Together AI"], icon: "together-color", shows: "本月已用（查不到余额）",
                         help: "Together 没有余额接口，这里显示这个项目本月的花费，统计到昨天。需要项目密钥。",
                         keyName: "项目密钥", keyHint: "这里要用 Together 的项目密钥（project API key）",
                         global: .init("api.together.ai", "https://api.together.ai/settings/projects"), isSpendOnly: true)
        case .kimiCode:
            return .init(group: .plans, title: "Kimi Code", aliases: ["Kimi For Coding", "Moonshot", "月之暗面"], icon: "kimi-color", shows: "5 小时和 7 天剩余额度",
                         help: "使用 Kimi Code 套餐的 API 密钥，和 Kimi 开放平台的密钥不同。", keyHint: "这里要用 Kimi Code 套餐的密钥，开放平台的密钥不行",
                         china: .init("api.kimi.com", "https://www.kimi.com/code/console"), global: .init("api.kimi.ai", "https://www.kimi.ai/code/console"))
        case .glmPlan:
            return .init(group: .plans, title: "GLM Coding Plan", aliases: ["智谱", "Zhipu", "Z.ai", "zai", "BigModel", "ChatGLM"], icon: "zhipu-color", shows: "5 小时和每周剩余额度",
                         help: "使用 GLM Coding Plan 个人套餐的 API 密钥，不支持团队套餐。", keyHint: "这里要用有 GLM Coding Plan 的账号的密钥，并选对站点",
                         china: .init("open.bigmodel.cn", "https://bigmodel.cn/usercenter/proj-mgmt/apikeys"), global: .init("api.z.ai", "https://z.ai/manage-apikey/apikey-list"))
        case .minimaxPlan:
            return .init(group: .plans, title: "MiniMax 套餐", aliases: ["MiniMax M Plan", "Token Plan", "MiniMax Coding Plan", "海螺"], icon: "minimax-color", shows: "5 小时和每周剩余额度",
                         help: "使用 M Plan 或 Token Plan 的订阅密钥，和按量付费的密钥不同。", keyName: "订阅密钥", keyHint: "这里要用套餐的订阅密钥，按量付费的密钥不行",
                         china: .init("api.minimax.cn", "https://platform.minimax.cn/"), global: .init("api.minimax.io", "https://platform.minimax.io/console/usage"))
        case .stepPlan:
            return .init(group: .plans, title: "阶跃 Step Plan", aliases: ["StepFun", "阶跃星辰", "Step Plan"], icon: "stepfun-color", shows: "套餐剩余额度，只支持中国站",
                         help: "使用 API 密钥查询 Step Plan 的剩余额度和到期时间，单位是 Credit。", china: .init("api.stepfun.com", "https://platform.stepfun.com/interface-key"))
        case .aliyun:
            return .init(group: .clouds, title: "阿里云（通义千问）", aliases: ["Qwen", "千问", "通义", "百炼", "Bailian", "Alibaba", "DashScope"], icon: "alibabacloud-color", shows: "整个账号的可用额度",
                         help: "通义千问没有单独的余额接口，这里显示整个阿里云账号的可用额度。请新建一个只读账单的 RAM 子账号，只给它 bss:DescribeAcccount 权限（阿里云的权限名就是三个 c），不要用主账号的 AccessKey。",
                         keyName: "AccessKey Secret", china: .init("business.aliyuncs.com", "https://ram.console.aliyun.com/users"),
                         global: .init("business.ap-southeast-1.aliyuncs.com", "https://ram.console.alibabacloud.com/users"))
        case .tencent:
            return .init(group: .clouds, title: "腾讯云（混元）", aliases: ["Tencent", "Hunyuan", "混元"], icon: "tencentcloud-color", shows: "整个账号的可用余额",
                         help: "混元没有单独的余额接口，这里显示整个腾讯云账号的可用余额。请新建一个子账号，只给它账单只读权限，不要用主账号的密钥。",
                         keyName: "SecretKey", china: .init("billing.tencentcloudapi.com", "https://console.cloud.tencent.com/cam/capi"),
                         global: .init("billing.intl.tencentcloudapi.com", "https://console.tencentcloud.com/cam/capi"))
        case .volcengine:
            return .init(group: .clouds, title: "火山引擎（豆包）", aliases: ["Volcengine", "Doubao", "豆包", "方舟", "Ark", "字节"], icon: "volcengine-color", shows: "整个账号的可用余额",
                         help: "豆包没有单独的余额接口，这里显示整个火山引擎账号的可用余额。请新建一个子用户，只给它账单只读权限，不要用主账号的密钥。",
                         keyName: "Secret Access Key", china: .init("open.volcengineapi.com", "https://console.volcengine.com/iam/keymanage/"))
        case .newapi:
            return .init(group: .relays, title: "New API / One API", aliases: ["NewAPI", "OneAPI", "中转站", "中转", "聚合"], icon: "newapi-color", shows: "这个令牌的剩余额度",
                         help: "填中转站的网址和令牌（通常以 sk- 开头）。显示的是这个令牌的剩余额度，不是整个账号的。金额按站点默认的 500000 = 1 美元换算，站点改过时可以调整。", keyName: "令牌")
        case .litellm:
            return .init(group: .relays, title: "LiteLLM", aliases: ["Lite LLM", "网关", "Proxy"], icon: nil, shows: "这个密钥的剩余预算",
                         help: "填 LiteLLM 网关的网址和密钥。设过预算时显示剩余，没设过只显示已用。")
        case .custom:
            return .init(group: .own, title: "自定义接口", aliases: ["API", "自定义", "自己添加"], icon: nil, shows: "填网址，从返回的数字里选",
                         help: "适合能用一个网址查到余额的服务。先测试，再从返回的数字里选出剩余、已用或总额。")
        case .manual:
            return .init(group: .own, title: "手动记录", aliases: ["手动", "手工", "记录"], icon: nil, shows: "自己填数字，不联网", help: "不联网，也不需要密钥。用过之后自己改数字。")
        }
    }
}
