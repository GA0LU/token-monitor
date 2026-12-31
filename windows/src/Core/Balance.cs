using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace TokenMonitor.Core;

/// <summary>名称会写进设置文件，不能改。</summary>
public enum ProviderKind
{
    DeepSeek, Aliyun, Kimi, SiliconFlow, OpenRouter, Custom,
    StepFun, MiniMax, Novita, VercelGateway, Fal, Venice, Poe, ElevenLabs, XaiApi, OpenAiCosts, ClaudeCosts, TogetherCosts, MistralCosts,
    KimiCode, GlmPlan, MiniMaxPlan, StepPlan, TencentCloud, Volcengine, NewApi, LiteLlm, Manual,
}

/// <summary>同一家有国内站和国际站时，两边账号和币种都不同。</summary>
public enum ProviderRegion { China, Global }

/// <summary>自定义接口。只取数字，不运行脚本。Multiplier 用于以分等为单位的接口。</summary>
public sealed record CustomApi(string Url = "", string Header = "Authorization", string Prefix = "Bearer ",
    string? RemainingPath = null, string? UsedPath = null, string? TotalPath = null, double Multiplier = 1);

/// <summary>用户自己填的余额。</summary>
/// <param name="Expires">到期或重置日期。</param>
/// <param name="Started">填到期日期的时间，倒计时条从这里算起。</param>
public sealed record ManualBalance(double Remaining, double? Total, DateTimeOffset UpdatedAt, DateTimeOffset? Expires = null, DateTimeOffset? Started = null)
{
    public bool IsExpired(DateTimeOffset now) => Expires <= now;
    public double? TimeFraction(DateTimeOffset now) => Expires is { } e && Started is { } s && e > now && e > s ? Math.Min((e - now) / (e - s), 1) : null;
}

/// <summary>一个账号的设置。不含密钥，密钥只在 Windows 凭据管理器里。</summary>
public sealed record ProviderConfig(Guid Id, ProviderKind Kind, string Name)
{
    public ProviderRegion Region { get; init; }
    /// <summary>接口没有说明币种时由用户选。</summary>
    public string Currency { get; init; } = "CNY";
    /// <summary>余额低于它时变橙色。</summary>
    public double? LowLine { get; init; }
    /// <summary>用户自己填的总额，有它才画进度条。</summary>
    public double? FullAmount { get; init; }
    public CustomApi Custom { get; init; } = new();

    /// <summary>手动记录时选的厂商，决定图标。</summary>
    public string? Brand { get; init; }
    /// <summary>首字图标的底色，为空时按名称固定选一个。</summary>
    public int? Color { get; init; }
    public string? Site { get; init; }
    public ManualBalance? Manual { get; init; }

    [JsonIgnore] public CatalogItem Info => Catalog.Find(Kind, Brand)!;
    /// <summary>要填地址：自定义接口和中转站。地址放在 Custom.Url 里。</summary>
    [JsonIgnore] public bool HasUrl => Kind is ProviderKind.Custom or ProviderKind.NewApi or ProviderKind.LiteLlm;
    [JsonIgnore] public bool IsPlan => Kind is ProviderKind.KimiCode or ProviderKind.GlmPlan or ProviderKind.MiniMaxPlan;
    /// <summary>只能查到本月花费，没有余额。</summary>
    [JsonIgnore] public bool IsCosts => Kind is ProviderKind.OpenAiCosts or ProviderKind.ClaudeCosts or ProviderKind.TogetherCosts or ProviderKind.MistralCosts;

    /// <summary>新添加时默认的提醒线。</summary>
    [JsonIgnore]
    public double? UsualLowLine => IsPlan || IsCosts ? null : Unit switch { "CNY" or "HKD" => 10, "JPY" => 300, "USD" or "EUR" or "GBP" => 2, _ => null };

    /// <summary>显示用的单位。</summary>
    [JsonIgnore]
    public string Unit => Info.UnitIsChosen ? Currency : Info.HasRegions && Region == ProviderRegion.Global ? "USD" : Info.Unit;

    bool China => Region == ProviderRegion.China;

    /// <summary>密钥会发往的主机。</summary>
    [JsonIgnore]
    public string? Host => Kind switch
    {
        ProviderKind.DeepSeek => "api.deepseek.com",
        ProviderKind.Kimi => China ? "api.moonshot.cn" : "api.moonshot.ai",
        ProviderKind.SiliconFlow => "api.siliconflow.cn", // 国际站已停用余额接口
        ProviderKind.StepFun => China ? "api.stepfun.com" : "api.stepfun.ai",
        ProviderKind.StepPlan => "api.stepfun.com",
        ProviderKind.MiniMax or ProviderKind.MiniMaxPlan => China ? "api.minimax.cn" : "api.minimax.io",
        ProviderKind.OpenRouter => "openrouter.ai",
        ProviderKind.Novita => "api.novita.ai",
        ProviderKind.VercelGateway => "ai-gateway.vercel.sh",
        ProviderKind.Fal => "api.fal.ai",
        ProviderKind.Venice => "api.venice.ai",
        ProviderKind.Poe => "api.poe.com",
        ProviderKind.ElevenLabs => "api.elevenlabs.io",
        ProviderKind.XaiApi => "management-api.x.ai",
        ProviderKind.TogetherCosts => "api.together.ai",
        ProviderKind.MistralCosts => "api.mistral.ai",
        ProviderKind.OpenAiCosts => "api.openai.com",
        ProviderKind.ClaudeCosts => "api.anthropic.com",
        ProviderKind.KimiCode => China ? "api.kimi.com" : "api.kimi.ai",
        ProviderKind.GlmPlan => China ? "open.bigmodel.cn" : "api.z.ai",
        ProviderKind.Aliyun => China ? "business.aliyuncs.com" : "business.ap-southeast-1.aliyuncs.com",
        ProviderKind.TencentCloud => China ? "billing.tencentcloudapi.com" : "billing.intl.tencentcloudapi.com",
        ProviderKind.Volcengine => "open.volcengineapi.com",
        ProviderKind.Manual => null,
        _ => BalanceClient.CustomUrl(Custom.Url)?.Authority.ToLowerInvariant(),
    };

    /// <summary>改了这些内容就要重新测试才能保存，旧数字也不再代表这个账号。</summary>
    [JsonIgnore]
    public string Connection => string.Join('\n', Kind, Host, HasUrl ? Custom : null, Info.UnitIsChosen ? Currency : null);
}

/// <param name="KeyId">只有阿里云用：AccessKey ID。</param>
public sealed record ProviderSecret(string Key, string? KeyId = null)
{
    public override string ToString() => "ProviderSecret"; // 免得哪天被写进文字里
}

public sealed record Money(string Currency, double? Remaining = null, double? Used = null, double? Total = null)
{
    public static string Format(double v, string currency)
    {
        // 积分、字符、DIEM 这类不是货币，数字写在前面，不补零。
        if (currency.Length != 3 || !currency.All(char.IsAsciiLetterUpper)) return v.ToString(v != 0 && Math.Abs(v) < 0.01 ? "0.####" : "#,0.##", CultureInfo.InvariantCulture) + " " + currency;
        var symbol = currency switch { "CNY" => "¥", "USD" => "$", "EUR" => "€", "GBP" => "£", "HKD" => "HK$", "JPY" => "JP¥", _ => currency + " " };
        // 不足一分的花费不能显示成 0。
        var digits = currency == "JPY" ? 0 : v != 0 && Math.Abs(v) < 0.01 ? 4 : 2;
        return (v < 0 ? "-" : "") + symbol + Math.Abs(v).ToString("N" + digits, CultureInfo.InvariantCulture);
    }
}

public sealed record Spend(string Label, double Amount);

/// <summary>一次查询的结果。多个币种分开放，从不相加。</summary>
public sealed record BalanceReading(IReadOnlyList<Money> Amounts, DateTimeOffset ObservedAt)
{
    /// <summary>接口直接给出的花费，币种同第一项。</summary>
    public IReadOnlyList<Spend> Spend { get; init; } = [];
    public bool IsUnlimited { get; init; }
    /// <summary>服务商说明余额已不够调用。</summary>
    public bool IsBlocked { get; init; }
    /// <summary>套餐的 5 小时、7 天限额。有它时没有金额。</summary>
    public IReadOnlyList<LimitWindow> Windows { get; init; } = [];
    /// <summary>已用数字指的是哪段时间，例如「本月已用」。</summary>
    public string UsedLabel { get; init; } = "已用";
    public DateTimeOffset? ResetsAt { get; init; }
    [JsonIgnore] public Money Main => Amounts.Count > 0 ? Amounts[0] : new("");
}

/// <param name="needsKey">要用户换密钥才能解决。</param>
public sealed class BalanceException(string message, bool needsKey = false) : Exception(message)
{
    public bool NeedsKey { get; } = needsKey;
    /// <summary>HTTP 状态码，不是 HTTP 错误时为 0。</summary>
    public int Status { get; init; }
}

public enum BalanceLevel { Normal, Low, Empty }

/// <summary>界面用的判断和文字。</summary>
public sealed record ProviderBalance(ProviderConfig Config, BalanceReading? Reading, BalanceException? Error, SpendEstimate? Estimate)
{
    public BalanceLevel Level =>
        Reading is not { IsUnlimited: false } r ? BalanceLevel.Normal
        : r.IsBlocked || r.Main.Remaining <= 0 ? BalanceLevel.Empty
        : r.Main.Remaining < Config.LowLine ? BalanceLevel.Low : BalanceLevel.Normal;

    /// <summary>只有知道总额时才有进度。</summary>
    public double? Fraction => Reading?.Main is { Remaining: { } left } m && (m.Total ?? Config.FullAmount) is > 0 and var total ? Math.Clamp(left / total, 0, 1) : null;

    public string? AmountText => Reading is not { } r ? null
        : r.IsUnlimited ? "无上限"
        : r.Main.Remaining is { } left ? "剩 " + Money.Format(left, r.Main.Currency)
        : r.Main.Used is { } used ? r.UsedLabel + " " + Money.Format(used, r.Main.Currency) : null;

    /// <summary>今天的花费，说明是接口给的还是估算的。</summary>
    public string? SpendText(DateTimeOffset now)
    {
        if (Reading is not { } r) return null;
        if (r.Spend.Count > 0) return $"{r.Spend[0].Label} {Money.Format(r.Spend[0].Amount, r.Main.Currency)}";
        if (Estimate is not { } e || (e.Today == 0 && e.Last7Days == 0)) return null; // 还没记到花费，不写 ¥0.00
        var today = Money.Format(e.Today, r.Main.Currency);
        return e.Since.LocalDateTime.Date == now.LocalDateTime.Date ? $"{e.Since.LocalDateTime:HH:mm} 起约花 {today}" : "今天约花 " + today;
    }

    /// <summary>较长一段时间的花费；记录不满 7 天时写明从哪天算起。</summary>
    public string? WeekText(DateTimeOffset now)
    {
        if (Reading is not { } r) return null;
        if (r.Spend.Count > 1) return $"{r.Spend[1].Label} {Money.Format(r.Spend[1].Amount, r.Main.Currency)}";
        if (Estimate is not { } e || e.Last7Days == 0 || e.Since.LocalDateTime.Date == now.LocalDateTime.Date) return null;
        return (e.Since.LocalDateTime.Date <= now.LocalDateTime.Date.AddDays(-6) ? "近 7 天约花 " : $"{e.Since.LocalDateTime:M月d日} 起约花 ") + Money.Format(e.Last7Days, r.Main.Currency);
    }
}

/// <param name="Since">第一次记录的时间。不满一天时要写明从什么时候算起。</param>
public sealed record SpendEstimate(DateTimeOffset Since, double Today, double Last7Days);

/// <summary>只记余额变化，不记接口原文。下降算花费，上升算充值，不计入。</summary>
public sealed class SpendLedger
{
    public sealed class Entry
    {
        public string Currency { get; set; } = "";
        public DateTimeOffset Since { get; set; }
        public double Last { get; set; }
        public Dictionary<DateOnly, double> Days { get; set; } = [];
    }
    public Dictionary<Guid, Entry> Entries { get; set; } = [];

    static DateOnly Day(DateTimeOffset t) => DateOnly.FromDateTime(t.LocalDateTime);

    public void Record(Guid id, Money money, DateTimeOffset now)
    {
        if (money.Remaining is not { } left) return;
        if (!Entries.TryGetValue(id, out var e) || e.Currency != money.Currency)
        {
            Entries[id] = new Entry { Currency = money.Currency, Since = now, Last = left };
            return;
        }
        var day = Day(now);
        if (e.Last - left > 1e-9) e.Days[day] = e.Days.GetValueOrDefault(day) + e.Last - left;
        e.Last = left;
        foreach (var old in e.Days.Keys.Where(d => d < day.AddDays(-7)).ToArray()) e.Days.Remove(old);
    }

    public SpendEstimate? Estimate(Guid id, DateTimeOffset now) => Entries.TryGetValue(id, out var e)
        ? new(e.Since, e.Days.GetValueOrDefault(Day(now)), e.Days.Where(d => d.Key >= Day(now).AddDays(-6)).Sum(d => d.Value)) : null;
}

/// <summary>自定义接口返回里的一个数字。</summary>
public sealed record NumericField(string Path, double Value);
