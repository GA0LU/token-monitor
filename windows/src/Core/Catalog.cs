namespace TokenMonitor.Core;

public enum ProviderGroup { Models, Plans, Clouds, Gateways, Own }

/// <summary>添加页里的一项。清单与 Mac 版共用，见 0.7 的厂商表。</summary>
/// <param name="Aliases">搜索用的别名，空格分开。</param>
public sealed record CatalogItem(ProviderKind Kind, string Name, ProviderGroup Group, string About, string? Icon = null, string Aliases = "")
{
    /// <summary>新添加时填的名称。</summary>
    public string DefaultName { get; init; } = Name;
    public string KeyLabel { get; init; } = "API 密钥";
    /// <summary>除密钥外还要填的一项，例如 AccessKey ID、Team ID。</summary>
    public string? IdLabel { get; init; }
    public string? KeyUrl { get; init; }
    /// <summary>官网，手动记录时可以从卡片打开。</summary>
    public string? Site { get; init; }
    /// <summary>接口没有说明单位，由用户选。</summary>
    public bool UnitIsChosen { get; init; }
    public string Unit { get; init; } = "CNY";
    public bool HasRegions { get; init; }
    public bool HasMultiplier { get; init; }

    public bool Matches(string query)
    {
        var all = $"{Name} {Aliases}";
        return query.Split(' ', StringSplitOptions.RemoveEmptyEntries).All(w => all.Contains(w, StringComparison.OrdinalIgnoreCase));
    }
}

public static class Catalog
{
    const string Balance = "使用 API 密钥查询账号余额。";
    const string Readonly = "这里显示的是整个云账号的余额，不只是模型费用。请新建一个只有账单只读权限的子账号，不要用主账号的密钥。";

    public static readonly CatalogItem[] Items =
    [
        new(ProviderKind.DeepSeek, "DeepSeek", ProviderGroup.Models, Balance, "deepseek", "深度求索") { KeyUrl = "https://platform.deepseek.com/api_keys" },
        new(ProviderKind.Kimi, "Kimi 开放平台", ProviderGroup.Models, "查询可用余额，包含代金券。中国站和国际站的密钥不通用。", "kimi", "moonshot 月之暗面")
            { DefaultName = "Kimi", HasRegions = true, KeyUrl = "https://platform.moonshot.cn/console/api-keys" },
        new(ProviderKind.SiliconFlow, "硅基流动", ProviderGroup.Models, "查询总余额，只支持中国站。接口没有说明币种，请按你的账号选择。", "siliconcloud", "siliconflow siliconcloud")
            { UnitIsChosen = true, KeyUrl = "https://cloud.siliconflow.cn/account/ak" },
        new(ProviderKind.StepFun, "阶跃星辰", ProviderGroup.Models, "查询账号余额。接口没有说明币种，请按你的账号选择。", "stepfun", "stepfun step")
            { UnitIsChosen = true, HasRegions = true, KeyUrl = "https://platform.stepfun.com/interface-key" },
        new(ProviderKind.MiniMax, "MiniMax", ProviderGroup.Models, "查询账号余额，包含透支额度。普通 API 密钥查不了，要用 Admin Key。", "minimax", "海螺 稀宇")
            { KeyLabel = "Admin Key", HasRegions = true, KeyUrl = "https://platform.minimax.cn/console/admin-keys" },
        new(ProviderKind.OpenRouter, "OpenRouter", ProviderGroup.Models, "普通密钥显示这个密钥自己的剩余上限；管理密钥显示整个账号的余额。", "openrouter") { Unit = "USD", KeyUrl = "https://openrouter.ai/settings/keys" },
        new(ProviderKind.Novita, "Novita", ProviderGroup.Models, Balance, "novita", "novita ai") { Unit = "USD", KeyUrl = "https://novita.ai/settings/key-management" },
        new(ProviderKind.VercelGateway, "Vercel AI Gateway", ProviderGroup.Models, "查询 AI Gateway 的余额和累计用量，不含 Token Pass。", "vercel") { KeyLabel = "Gateway API 密钥", Unit = "USD" },
        new(ProviderKind.Fal, "fal", ProviderGroup.Models, "查询账号余额，创建密钥时选 READONLY 或 BILLING 权限。", "fal", "fal.ai") { Unit = "USD", KeyUrl = "https://fal.ai/dashboard/keys" },
        new(ProviderKind.Venice, "Venice", ProviderGroup.Models, "查询美元余额；没有美元余额时显示 DIEM。", "venice") { Unit = "USD", KeyUrl = "https://venice.ai/settings/api" },
        new(ProviderKind.Poe, "Poe", ProviderGroup.Models, "查询当前剩余积分。", "poe", "quora") { Unit = "积分", KeyUrl = "https://poe.com/api/keys" },
        new(ProviderKind.ElevenLabs, "ElevenLabs", ProviderGroup.Models, "查询本期剩余的字符数。", "elevenlabs", "11labs 语音") { Unit = "字符", KeyUrl = "https://elevenlabs.io/app/settings/api-keys" },
        new(ProviderKind.XaiApi, "xAI API", ProviderGroup.Models, "查询预付余额，要用管理密钥和 Team ID。Grok 订阅的额度在上面的 Grok 里，不用在这里添加。", "xai", "grok api")
            { KeyLabel = "管理密钥", IdLabel = "Team ID", Unit = "USD", KeyUrl = "https://console.x.ai" },
        new(ProviderKind.OpenAiCosts, "OpenAI API", ProviderGroup.Models, "OpenAI 没有余额接口，这里显示本月的 API 花费。要用组织的 Admin Key。ChatGPT 和 Codex 的额度不用在这里添加。", "openai", "gpt chatgpt")
            { KeyLabel = "Admin Key", Unit = "USD", KeyUrl = "https://platform.openai.com/settings/organization/admin-keys" },
        new(ProviderKind.ClaudeCosts, "Claude API", ProviderGroup.Models, "Anthropic 没有余额接口，这里显示本月的 API 花费。要用组织的 Admin Key，个人账号建不了。Claude 订阅的额度不用在这里添加。", "anthropic", "anthropic")
            { KeyLabel = "Admin Key", Unit = "USD", KeyUrl = "https://platform.claude.com/settings/admin-keys" },
        new(ProviderKind.TogetherCosts, "Together", ProviderGroup.Models, "没有查到余额接口，这里显示本月的花费，数据到昨天为止。", "together", "together ai") { KeyLabel = "项目 API 密钥", Unit = "USD", KeyUrl = "https://api.together.ai/settings/api-keys" },
        new(ProviderKind.MistralCosts, "Mistral", ProviderGroup.Models, "没有查到余额接口，这里显示本月套餐外的花费。要用 Admin Key。", "mistral") { KeyLabel = "Admin Key", Unit = "EUR", KeyUrl = "https://admin.mistral.ai" },

        new(ProviderKind.KimiCode, "Kimi Code", ProviderGroup.Plans, "显示套餐的 5 小时和 7 天剩余。", "kimi", "moonshot 月之暗面 编程 套餐") { HasRegions = true },
        new(ProviderKind.GlmPlan, "GLM Coding Plan", ProviderGroup.Plans, "显示智谱编程套餐的 5 小时和 7 天剩余，只支持个人套餐。", "zhipu", "智谱 zhipu z.ai bigmodel 编程 套餐")
            { DefaultName = "GLM", HasRegions = true, KeyUrl = "https://open.bigmodel.cn/usercenter/apikeys" },
        new(ProviderKind.MiniMaxPlan, "MiniMax 套餐", ProviderGroup.Plans, "显示套餐的 5 小时和 7 天剩余。", "minimax", "token plan coding 海螺 稀宇 编程") { KeyLabel = "套餐的 API 密钥", HasRegions = true },
        new(ProviderKind.StepPlan, "阶跃星辰 Step Plan", ProviderGroup.Plans, "显示中国站套餐剩余的额度。", "stepfun", "stepfun 编程 套餐") { Unit = "额度", KeyUrl = "https://platform.stepfun.com/interface-key" },

        new(ProviderKind.Aliyun, "阿里云（通义千问）", ProviderGroup.Clouds, "通义千问没有单独的余额接口，这里显示整个阿里云账号的可用额度。请新建一个只读账单的 RAM 子账号，只给它 bss:DescribeAcccount 权限（阿里云的权限名就是三个 c），不要用主账号的 AccessKey。", "qwen", "qwen 通义 千问 百炼 aliyun alibaba")
            { DefaultName = "阿里云账号", KeyLabel = "AccessKey Secret", IdLabel = "AccessKey ID", HasRegions = true, KeyUrl = "https://ram.console.aliyun.com/users" },
        new(ProviderKind.TencentCloud, "腾讯云（混元）", ProviderGroup.Clouds, Readonly, "tencentcloud", "混元 hunyuan 元宝 tencent")
            { DefaultName = "腾讯云账号", KeyLabel = "SecretKey", IdLabel = "SecretId", HasRegions = true, KeyUrl = "https://console.cloud.tencent.com/cam/capi" },
        new(ProviderKind.Volcengine, "火山引擎（豆包）", ProviderGroup.Clouds, Readonly, "volcengine", "豆包 doubao 方舟 ark 字节 seed")
            { DefaultName = "火山引擎账号", KeyLabel = "Secret Access Key", IdLabel = "Access Key ID", KeyUrl = "https://console.volcengine.com/iam/keymanage" },

        new(ProviderKind.NewApi, "New API / One API 中转站", ProviderGroup.Gateways, "填站点地址和你的 sk- 密钥。各站的换算数和单位可能不同，和站里显示的不一致时，改「单位」和「单位换算」。", "newapi", "newapi oneapi 中转 代理 relay")
            { DefaultName = "我的中转站", UnitIsChosen = true, Unit = "USD", HasMultiplier = true },
        new(ProviderKind.LiteLlm, "LiteLLM", ProviderGroup.Gateways, "填网关地址和密钥，显示这个密钥的预算和已用。没有设预算时只显示已用。", null, "网关 gateway proxy") { Unit = "USD" },

        new(ProviderKind.Custom, "自定义接口", ProviderGroup.Own, "适合能用一个地址查到余额的服务。先测试，再从返回的数字里选一个。", null, "自己添加 手动 其他 custom") { DefaultName = "", UnitIsChosen = true, HasMultiplier = true },
        new(ProviderKind.Manual, "手动记录", ProviderGroup.Own, "自己填余额，不联网，不需要密钥。以后点卡片上的「更新」改数字。", null, "自己添加 其他 手动 manual") { DefaultName = "", UnitIsChosen = true },

        .. new[]
        {
            ("Google Gemini API", "gemini", "google aistudio 谷歌", "USD", "https://aistudio.google.com/usage"),
            ("Groq", "groq", "", "USD", "https://console.groq.com"),
            ("Cohere", "cohere", "", "USD", "https://dashboard.cohere.com"),
            ("Perplexity", "perplexity", "", "USD", "https://www.perplexity.ai/settings/api"),
            ("DeepInfra", "deepinfra", "", "USD", "https://deepinfra.com/dash/billing"),
            ("百度千帆", "baiducloud", "文心 ernie qianfan baidu", "CNY", "https://console.bce.baidu.com/qianfan"),
            ("讯飞星火", "spark", "spark iflytek xunfei", "CNY", "https://console.xfyun.cn"),
            ("百川", "baichuan", "baichuan", "CNY", "https://platform.baichuan-ai.com"),
            ("零一万物", "yi", "yi 01ai lingyi", "CNY", "https://platform.lingyiwanwu.com"),
            ("智谱 API 余额", "zhipu", "glm zhipu bigmodel", "CNY", "https://open.bigmodel.cn"),
            ("小米 MiMo", "xiaomimimo", "xiaomi mimo", "CNY", "https://platform.xiaomimimo.com"),
        }.Select(m => new CatalogItem(ProviderKind.Manual, m.Item1, ProviderGroup.Models, "没有查到公开的余额接口，可以手动记录。", m.Item2, m.Item3) { Unit = m.Item4, Site = m.Item5, UnitIsChosen = true }),
    ];

    /// <summary>没有图标编号对应的手动记录，用通用的那一项。</summary>
    public static CatalogItem? Find(ProviderKind kind, string? brand = null) =>
        (brand is null ? null : Items.FirstOrDefault(i => i.Kind == kind && i.Icon == brand)) ?? Items.LastOrDefault(i => i.Kind == kind && (kind != ProviderKind.Manual || i.Icon is null));

    public static string Title(ProviderGroup g) => g switch
    {
        ProviderGroup.Models => "模型服务商", ProviderGroup.Plans => "套餐限额", ProviderGroup.Clouds => "云账号", ProviderGroup.Gateways => "中转站和网关", _ => "自己添加",
    };

    /// <summary>自己添加的两项一直在，搜不到时直接能用。</summary>
    public static IEnumerable<CatalogItem> Search(string query) => Items.Where(i => i.Matches(query) || i is { Group: ProviderGroup.Own }).OrderBy(i => i.Group);
}
