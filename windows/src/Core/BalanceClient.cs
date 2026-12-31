using System.Globalization;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace TokenMonitor.Core;

/// <summary>查询余额。密钥只放在请求头里，只发给该服务商的主机；错误文字里不带接口原文。</summary>
public sealed partial class BalanceClient(HttpMessageHandler? handler = null)
{
    // 不存 cookie，也不跟随跳转，密钥不会被带到别的主机。
    readonly HttpClient http = new(handler ?? new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false }) { Timeout = TimeSpan.FromSeconds(20) };

    public async Task<BalanceReading> ReadAsync(ProviderConfig c, ProviderSecret secret, DateTimeOffset now)
    {
        try
        {
            CheckKey(c, secret);
            return await QueryAsync(c, secret, now);
        }
        catch (BalanceException e) when (e.Status is 401 or 403 && c.Info.KeyLabel.Contains("Admin"))
        {
            throw new BalanceException($"密钥不能用，这里要填 {c.Info.KeyLabel}，不是普通的 API 密钥", true);
        }
    }

    async Task<BalanceReading> QueryAsync(ProviderConfig c, ProviderSecret secret, DateTimeOffset now)
    {
        Task<JsonElement> Get(string path) => GetAsync(c, path, secret);
        BalanceReading One(double? left, string? unit = null, double? used = null, double? total = null) =>
            left is null && used is null ? throw new BalanceException("返回里没有余额") : new([new(unit ?? c.Unit, left, used, total)], now);
        switch (c.Kind)
        {
            case ProviderKind.Manual:
                return c.Manual is { } m ? new([new(c.Unit, m.Remaining, null, m.Total)], m.UpdatedAt) { ResetsAt = m.Expires } : throw new BalanceException("还没有填写余额");
            case ProviderKind.DeepSeek: return DeepSeek(await Get("/user/balance"), now);
            case ProviderKind.Kimi: return One(Number(Data(await Get("/v1/users/me/balance"), 0), "available_balance"));
            case ProviderKind.SiliconFlow: return One(Number(Data(await Get("/v1/user/info"), 20000), "totalBalance"));
            case ProviderKind.StepFun: return One(Number(await Get("/v1/accounts"), "balance"));
            case ProviderKind.MiniMax:
                var minimax = MiniMaxOk(await Get("/v1/admin/balance"));
                return One(Number(minimax, "available_amount"), minimax.Str("currency"));
            case ProviderKind.Novita: return One(Number(await Get("/openapi/v1/billing/balance/detail"), "availableBalance") / 10000);
            case ProviderKind.VercelGateway:
                var vercel = await Get("/v1/credits");
                return One(Number(vercel, "balance"), used: Amount(vercel.Get("total_used")));
            case ProviderKind.Fal:
                var fal = (await Get("/v1/account/billing?expand=credits")).Get("credits") ?? throw new BalanceException("返回里没有余额");
                return One(Number(fal, "current_balance"), fal.Str("currency"));
            case ProviderKind.Venice:
                var venice = await Get("/api/v1/billing/balance");
                var balances = venice.Get("balances") ?? throw new BalanceException("返回里没有余额");
                return Amount(balances.Get("usd")) is { } usd ? One(usd)
                    : One(Number(balances, "diem"), "DIEM", total: Amount(venice.Get("diemEpochAllocation")));
            case ProviderKind.Poe: return One(Number(await Get("/usage/current_balance"), "current_point_balance"));
            case ProviderKind.ElevenLabs:
                var voice = await Get("/v1/user/subscription");
                var (count, limit) = (Number(voice, "character_count"), Number(voice, "character_limit"));
                return One(limit - count, used: count, total: limit) with { ResetsAt = Unix(Amount(voice.Get("next_character_count_reset_unix"))) };
            case ProviderKind.XaiApi:
                if (secret.KeyId is not { Length: > 0 } team || !team.All(ch => char.IsAsciiLetterOrDigit(ch) || ch == '-')) throw new BalanceException("请填写 Team ID", true);
                var xai = (await Get($"/v1/billing/teams/{team}/prepaid/balance")).Get("total") ?? throw new BalanceException("返回里没有余额");
                return One(-Number(xai, "val") / 100 + 0.0); // 充值记成负数，单位是美分
            case ProviderKind.OpenAiCosts:
                return await CostsAsync(c, secret, $"/v1/organization/costs?start_time={MonthStart(now).ToUnixTimeSeconds()}&bucket_width=1d&limit=31", now);
            case ProviderKind.ClaudeCosts:
                return await CostsAsync(c, secret, $"/v1/organizations/analytics/cost?starting_at={MonthStart(now):yyyy-MM-dd'T'HH:mm:ss'Z'}", now);
            case ProviderKind.TogetherCosts: return await CostsAsync(c, secret, $"/v1/billing/usage?month={now.UtcDateTime:yyyy-MM}", now);
            case ProviderKind.MistralCosts:
                var limits = (await Get("/v1/admin/spending-cap")).Get("limits") ?? throw new BalanceException("返回里没有花费");
                return One(null, limits.Str("currency")?.ToUpperInvariant(), Number(limits.Get("completion") ?? limits, "usage")) with { UsedLabel = "本月已用" };
            case ProviderKind.StepPlan:
                var buckets = ((await Get("/step_plan/v1/usage")).Get("quota") ?? throw new BalanceException("返回里没有套餐额度")).Items("credit_buckets")
                    .Select(b => (Left: Number(b, "remaining"), Total: Number(b, "total"), Until: UnixMs(Amount(b.Get("expires_at_ms"))))).Where(b => !(b.Until <= now)).ToArray();
                if (buckets.Length == 0) throw new BalanceException("没有还在有效期内的套餐额度");
                return One(buckets.Sum(b => b.Left), total: buckets.Sum(b => b.Total)) with { ResetsAt = buckets.Min(b => b.Until) };
            case ProviderKind.KimiCode: return Plan(KimiWindows(await Get("/coding/v1/usages")), now);
            case ProviderKind.GlmPlan: return Plan(GlmWindows(await Get("/api/monitor/usage/quota/limit")), now);
            case ProviderKind.MiniMaxPlan: return Plan(MiniMaxWindows(MiniMaxOk(await Get("/backend/account/token_plan/remains_percent"))), now);
            case ProviderKind.NewApi: return await NewApiAsync(c, secret, now);
            case ProviderKind.LiteLlm:
                var info = (await Get("/key/info")).Get("info") ?? throw new BalanceException("返回里没有余额");
                var (spend, budget) = (Amount(info.Get("spend")), Amount(info.Get("max_budget")));
                return One(budget - spend, used: spend, total: budget) with
                {
                    ResetsAt = DateTimeOffset.TryParse(info.Str("budget_reset_at"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var reset) ? reset : null,
                };
            case ProviderKind.OpenRouter:
                var key = Data(await Get("/api/v1/key"), null);
                // 管理密钥能查整个账号的余额，普通密钥只能查自己的上限。
                if (key.Get("is_management_key")?.ValueKind != JsonValueKind.True) return OpenRouterKey(key, now);
                var credits = Data(await Get("/api/v1/credits"), null);
                // 累计充值不是「总额」，用它画进度条会越来越短，所以不给 Total。
                return One(Number(credits, "total_credits") - Number(credits, "total_usage"));
            case ProviderKind.Aliyun: return await AliyunAsync(c, secret, now);
            case ProviderKind.TencentCloud: return await TencentAsync(c, secret, now);
            case ProviderKind.Volcengine: return await VolcengineAsync(c, secret, now);
            default: return Custom(await CustomAsync(c, secret), c, now);
        }
    }

    /// <summary>自定义接口的「测试」：列出返回里所有的数字供用户挑选。</summary>
    public async Task<IReadOnlyList<NumericField>> FieldsAsync(ProviderConfig c, ProviderSecret secret)
    {
        CheckKey(c, secret);
        var list = NumericFields(await CustomAsync(c, secret));
        return list.Count > 0 ? list : throw new BalanceException("接口有返回，但里面没有数字");
    }

    // MARK: 请求

    static bool IsPlain(string s) => s.All(ch => ch is > ' ' and < '\x7f');

    static void CheckKey(ProviderConfig c, ProviderSecret secret)
    {
        var key = secret.Key;
        if (c.Kind == ProviderKind.Manual || (key.Length == 0 && c.Kind == ProviderKind.Custom)) return; // 自定义接口可能不用密钥，例如本机服务
        if (key.Length == 0) throw new BalanceException("还没有填写密钥", true);
        if (!IsPlain(key)) throw new BalanceException("密钥里有空格或其他不该有的字符", true);
    }

    Task<JsonElement> GetAsync(ProviderConfig c, string path, ProviderSecret secret)
    {
        var root = c.HasUrl ? SiteRoot(c.Custom.Url) ?? throw new BalanceException("站点地址要以 https:// 开头") : $"https://{c.Host}";
        var r = new HttpRequestMessage(HttpMethod.Get, root + path);
        var (name, value) = c.Kind switch
        {
            ProviderKind.ElevenLabs => ("xi-api-key", secret.Key),
            ProviderKind.ClaudeCosts or ProviderKind.MistralCosts => ("x-api-key", secret.Key),
            ProviderKind.Fal => ("Authorization", "Key " + secret.Key),
            ProviderKind.GlmPlan => ("Authorization", secret.Key), // 这个接口不加 Bearer
            _ => ("Authorization", "Bearer " + secret.Key),
        };
        r.Headers.TryAddWithoutValidation(name, value);
        if (c.Kind == ProviderKind.ClaudeCosts)
        {
            r.Headers.TryAddWithoutValidation("anthropic-version", "2026-10-21");
            r.Headers.TryAddWithoutValidation("anthropic-beta", "analytics-usage-cost-2026-08-24");
        }
        return SendAsync(r);
    }

    /// <summary>中转站的地址：去掉末尾的 / 和 /v1，用户常把 API 地址整个贴进来。</summary>
    public static string? SiteRoot(string s)
    {
        if (CustomUrl(s) is not { Query: "" } u) return null;
        var path = u.AbsolutePath.TrimEnd('/');
        if (path.EndsWith("/v1", StringComparison.OrdinalIgnoreCase)) path = path[..^3].TrimEnd('/');
        return u.GetLeftPart(UriPartial.Authority) + path;
    }

    async Task<(int Status, string Body)> FetchAsync(HttpRequestMessage r)
    {
        using var _ = r;
        r.Headers.TryAddWithoutValidation("Accept", "application/json");
        r.Headers.TryAddWithoutValidation("User-Agent", "TokenMonitor");
        try
        {
            using var response = await http.SendAsync(r);
            return ((int)response.StatusCode, await response.Content.ReadAsStringAsync());
        }
        catch (TaskCanceledException) { throw new BalanceException("连接超时"); }
        catch (HttpRequestException e)
        {
            throw new BalanceException(e.HttpRequestError == HttpRequestError.SecureConnectionError ? "对方的安全证书有问题，没有发送密钥" : "连接不上服务商");
        }
    }

    async Task<JsonElement> SendAsync(HttpRequestMessage r)
    {
        var (status, body) = await FetchAsync(r);
        if (HttpFailure(status) is { } f) throw f;
        return Json.Parse(body) ?? throw new BalanceException("返回的内容无法识别");
    }

    static BalanceException? HttpFailure(int status) => status is >= 200 and < 300 ? null : HttpError(status) is var e ? new(e.Message, e.NeedsKey) { Status = status } : null;

    static BalanceException HttpError(int status) => status switch
    {
        >= 300 and < 400 => new("服务商要跳转到别的地址，为保护密钥没有跟随"),
        401 => new("密钥无效或已过期", true),
        403 => new("这个密钥没有查看余额的权限", true),
        404 => new("接口地址不存在（404）"),
        429 => new("请求太频繁，稍后自动重试"),
        >= 500 => new($"服务商暂时出错（{status}）"),
        _ => new($"接口返回错误 {status}"),
    };

    // MARK: 解析

    /// <summary>数字、数字字符串，允许千位逗号；布尔值不算。</summary>
    static double? Amount(JsonElement? v) => v switch
    {
        { ValueKind: JsonValueKind.Number } n when double.IsFinite(n.GetDouble()) => n.GetDouble(),
        { ValueKind: JsonValueKind.String } s when AmountPattern().IsMatch(s.GetString()!.Trim()) =>
            double.Parse(s.GetString()!.Trim().Replace(",", ""), CultureInfo.InvariantCulture),
        _ => null,
    };

    static double Number(JsonElement o, string name) => Amount(o.Get(name)) ?? throw new BalanceException("返回里没有余额");

    static JsonElement Data(JsonElement o, double? okCode) =>
        // 有几家密钥无效时仍返回 HTTP 200，要看内容。
        o.Get("success")?.ValueKind == JsonValueKind.False || Amount(o.Get("code")) == 401 ? throw new BalanceException("密钥无效，或没有查询权限", true) :
        (okCode is null || (Amount(o.Get("code")) ?? okCode) == okCode) && o.Get("data") is { ValueKind: JsonValueKind.Object } d ? d
        : throw new BalanceException("服务商没有返回余额");

    static DateTimeOffset MonthStart(DateTimeOffset now) => new(now.UtcDateTime.Year, now.UtcDateTime.Month, 1, 0, 0, 0, TimeSpan.Zero);
    static DateTimeOffset? Unix(double? seconds) => seconds is > 0 and < 253402300800 and var s ? DateTimeOffset.FromUnixTimeSeconds((long)s) : null;
    static DateTimeOffset? UnixMs(double? ms) => Unix(ms / 1000);

    /// <summary>把各页的花费加总。只有花费，没有余额。</summary>
    async Task<BalanceReading> CostsAsync(ProviderConfig c, ProviderSecret secret, string path, DateTimeOffset now)
    {
        // 三家的格式不同：OpenAI 是 results[].amount.value（美元），Claude 是 cost.amount（美分），Together 是 line_items[].cost（美元）。
        IEnumerable<double> Costs(JsonElement d) => c.Kind switch
        {
            ProviderKind.OpenAiCosts => d.Items("results").Select(r => Number(r.Get("amount") ?? r, "value")),
            ProviderKind.ClaudeCosts => [Number(d.Get("cost") ?? d, "amount") / 100],
            _ => d.Items("line_items").Select(l => Number(l, "cost")),
        };
        var after = c.Kind == ProviderKind.TogetherCosts;
        double sum = 0;
        string? page = null;
        for (var i = 0; i < 50; i++)
        {
            var o = await GetAsync(c, page is null ? path : $"{path}&{(after ? "after" : "page")}={Uri.EscapeDataString(page)}", secret);
            if (o.Get("data") is not { ValueKind: JsonValueKind.Array }) throw new BalanceException("返回里没有花费");
            sum += o.Items("data").SelectMany(Costs).Sum();
            page = o.Str(after ? "next_cursor" : "next_page");
            var more = after ? !string.IsNullOrEmpty(page) : o.Get("has_more")?.ValueKind == JsonValueKind.True;
            if (!more) return new([new("USD", Used: sum)], now) { UsedLabel = "本月已用" };
            if (string.IsNullOrEmpty(page)) throw new BalanceException("返回的内容无法识别");
        }
        throw new BalanceException("花费记录太多，没有查完"); // 不显示少算的数字
    }

    // MARK: 套餐限额

    static BalanceReading Plan(IEnumerable<LimitWindow> windows, DateTimeOffset now)
    {
        var list = windows.OrderBy(w => w.Minutes).ToArray();
        return list.Length == 0 ? throw new BalanceException("返回里没有套餐限额，请确认已订阅") : new([], now) { Windows = list };
    }

    static DateTimeOffset? Time(string? s) => DateTimeOffset.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var t) ? t : null;

    static LimitWindow? KimiWindow(JsonElement d, int minutes)
    {
        var limit = Amount(d.Get("limit"));
        if (limit is not > 0) return null;
        var used = Amount(d.Get("used")) ?? limit - Amount(d.Get("remaining"));
        return used is null ? null : new(minutes, Math.Clamp(used.Value / limit.Value * 100, 0, 100), Time(d.Str("resetTime") ?? d.Str("reset_time")));
    }

    static IEnumerable<LimitWindow> KimiWindows(JsonElement o)
    {
        // 新格式直接给比例，旧格式给数量。
        if (o.Get("usages") is { ValueKind: JsonValueKind.Object } usages)
        {
            foreach (var (name, minutes) in new[] { ("limit_5h", 300), ("limit_7d", 10080) })
                if (usages.Get(name) is { } u && Amount(u.Get("used_ratio")) is { } ratio) yield return new(minutes, Math.Clamp(ratio * 100, 0, 100), Time(u.Str("reset_time")));
            yield break;
        }
        if (o.Get("usage") is { } week && KimiWindow(week, 10080) is { } w) yield return w;
        foreach (var l in o.Items("limits"))
            if (l.Get("window") is { } window && Amount(window.Get("duration")) == 300 && window.Str("timeUnit")?.Contains("MINUTE") != false
                && l.Get("detail") is { } detail && KimiWindow(detail, 300) is { } s) { yield return s; yield break; }
    }

    static IEnumerable<LimitWindow> GlmWindows(JsonElement o)
    {
        foreach (var l in Data(o, null).Items("limits").Where(l => l.Str("type") == "TOKENS_LIMIT"))
        {
            // unit 3 是小时，6 是周。认不出长度的不猜，只写「额度」。
            var minutes = (Amount(l.Get("unit")), Amount(l.Get("number"))) switch { (3, 5) => 300, (6, 1) => 10080, _ => 0 };
            if (Amount(l.Get("percentage")) is { } used) yield return new(minutes, Math.Clamp(used, 0, 100), UnixMs(Amount(l.Get("nextResetTime"))));
        }
    }

    static JsonElement MiniMaxOk(JsonElement o) => o.Get("base_resp") is { } r && Amount(r.Get("status_code")) is { } code && code != 0
        ? throw (code is 1004 or 1016 or 2049 ? new BalanceException("密钥无效或类型不对", true) : new BalanceException($"服务商返回错误 {code:0}")) : o;

    static IEnumerable<LimitWindow> MiniMaxWindows(JsonElement o)
    {
        // 同一套餐的各个模型共用额度时数字相同；不同时取用得最多的，避免显得比实际宽裕。
        LimitWindow? Most(string used, string end, int minutes) => o.Items("model_remains")
            .Select(m => Amount(m.Get(used) is { ValueKind: JsonValueKind.String } s ? Percent(s) : m.Get(used)) is { } v ? new LimitWindow(minutes, Math.Clamp(v, 0, 100), UnixMs(Amount(m.Get(end)))) : null)
            .OfType<LimitWindow>().MaxBy(w => w.UsedPercent);
        if (Most("current_interval_used_percent", "end_time", 300) is { } five) yield return five;
        if (Most("current_weekly_used_percent", "weekly_end_time", 10080) is { } week) yield return week;
        static JsonElement? Percent(JsonElement s) => Json.Parse($"\"{s.GetString()!.Trim().TrimEnd('%')}\"");
    }

    // MARK: 中转站

    async Task<BalanceReading> NewApiAsync(ProviderConfig c, ProviderSecret secret, DateTimeOffset now)
    {
        try
        {
            var d = Data(await GetAsync(c, "/api/usage/token", secret), null);
            double Scaled(string name) => Number(d, name) * c.Custom.Multiplier;
            return d.Get("unlimited_quota")?.ValueKind == JsonValueKind.True
                ? new([new(c.Unit, Used: Scaled("total_used"))], now) { IsUnlimited = true }
                : new([new(c.Unit, Scaled("total_available"), Scaled("total_used"), Scaled("total_granted"))], now);
        }
        catch (BalanceException e) when (e.Status == 404)
        {
            // 老站点只有 One API 的接口，金额已经换算过。
            var total = Number(await GetAsync(c, "/v1/dashboard/billing/subscription", secret), "hard_limit_usd");
            var used = Number(await GetAsync(c, "/v1/dashboard/billing/usage", secret), "total_usage") / 100;
            return new([new(c.Unit, total - used, used, total)], now) { IsUnlimited = total >= 100000000 }; // 这个数表示不限额
        }
    }

    static BalanceReading DeepSeek(JsonElement o, DateTimeOffset now)
    {
        var all = o.Items("balance_infos").Select(r => new Money(r.Str("currency") ?? "CNY", Number(r, "total_balance"))).ToArray();
        if (all.Length == 0) throw new BalanceException("返回里没有余额");
        // 空的币种不显示；全空时留第一个。
        var filled = all.Where(m => m.Remaining != 0).ToArray();
        return new(filled.Length == 0 ? all[..1] : filled, now) { IsBlocked = o.Get("is_available")?.ValueKind == JsonValueKind.False };
    }

    static BalanceReading OpenRouterKey(JsonElement d, DateTimeOffset now)
    {
        var money = new Money("USD", Amount(d.Get("limit_remaining")), Amount(d.Get("usage")), Amount(d.Get("limit")));
        // 只有明确写着没有上限才算，字段缺失是格式变了。
        bool IsNull(string name) => d.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Null;
        if (money.Remaining is null && !IsNull("limit") && !IsNull("limit_remaining")) throw new BalanceException("返回里没有余额");
        var spend = new[] { ("今天花费", "usage_daily"), ("本周花费", "usage_weekly"), ("本月花费", "usage_monthly") }
            .Where(s => Amount(d.Get(s.Item2)) is not null).Select(s => new Spend(s.Item1, Amount(d.Get(s.Item2))!.Value)).ToArray();
        return new([money], now) { Spend = spend, IsUnlimited = money.Remaining is null };
    }

    // MARK: 自定义接口

    /// <summary>只接受 HTTPS 地址，本机服务可以用 HTTP。地址里不能带用户名或密码。</summary>
    public static Uri? CustomUrl(string s) =>
        Uri.TryCreate(s.Trim(), UriKind.Absolute, out var u) && (u.Scheme == "https" || (u.Scheme == "http" && u.IsLoopback)) && u.Host != "" && u.UserInfo == "" && u.Fragment == "" ? u : null;

    Task<JsonElement> CustomAsync(ProviderConfig c, ProviderSecret secret)
    {
        var url = CustomUrl(c.Custom.Url) ?? throw new BalanceException("地址要以 https:// 开头，并且不能带用户名或密码");
        var header = c.Custom.Header.Trim();
        if (!HeaderPattern().IsMatch(header) || !IsPlain(c.Custom.Prefix.Replace(" ", ""))) throw new BalanceException("请求头名称或前缀里有不该有的字符");
        var r = new HttpRequestMessage(HttpMethod.Get, url);
        if (secret.Key.Length > 0 && !r.Headers.TryAddWithoutValidation(header, c.Custom.Prefix + secret.Key)) throw new BalanceException("不能用这个请求头名称");
        return SendAsync(r);
    }

    public static IReadOnlyList<NumericField> NumericFields(JsonElement value)
    {
        var found = new List<NumericField>();
        void Walk(JsonElement v, string[] path)
        {
            if (found.Count >= 200 || path.Length >= 12) return;
            if (v.ValueKind == JsonValueKind.Object) foreach (var p in v.EnumerateObject()) Walk(p.Value, [.. path, p.Name.Replace("~", "~0").Replace(".", "~1")]);
            else if (v.ValueKind == JsonValueKind.Array) foreach (var (i, e) in v.EnumerateArray().Take(50).Index()) Walk(e, [.. path, i.ToString()]);
            else if (Amount(v) is { } n) found.Add(new(string.Join('.', path), n));
        }
        Walk(value, []);
        return found;
    }

    static BalanceReading Custom(JsonElement value, ProviderConfig c, DateTimeOffset now)
    {
        double? Pick(string? path)
        {
            if (string.IsNullOrEmpty(path)) return null;
            JsonElement? v = value;
            foreach (var part in path.Split('.'))
                v = v switch
                {
                    { ValueKind: JsonValueKind.Object } o => o.Get(part.Replace("~1", ".").Replace("~0", "~")),
                    { ValueKind: JsonValueKind.Array } a when int.TryParse(part, out var i) && i >= 0 && i < a.GetArrayLength() => a[i],
                    _ => null,
                };
            return (Amount(v) ?? throw new BalanceException("返回里找不到之前选的数字，请重新测试")) * c.Custom.Multiplier;
        }
        var m = new Money(c.Currency, Pick(c.Custom.RemainingPath), Pick(c.Custom.UsedPath), Pick(c.Custom.TotalPath));
        if (m.Remaining is null) m = m with { Remaining = m.Total - m.Used };
        return m.Remaining is null && m.Used is null ? throw new BalanceException("请选择哪个数字是剩余或已用") : new([m], now);
    }

    // MARK: 阿里云

    static string Hex(byte[] b) => Convert.ToHexStringLower(b);
    static string Sha256(string s) => Hex(SHA256.HashData(Encoding.UTF8.GetBytes(s)));

    /// <summary>阿里云 V3 签名（ACS3-HMAC-SHA256）。</summary>
    public static HttpRequestMessage AliyunRequest(string host, string action, string version, SortedDictionary<string, string> query,
        string keyId, string secret, string nonce, DateTimeOffset date)
    {
        var body = Sha256("");
        var headers = new SortedDictionary<string, string>(StringComparer.Ordinal)
        {
            ["host"] = host, ["x-acs-action"] = action, ["x-acs-content-sha256"] = body,
            ["x-acs-date"] = date.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture),
            ["x-acs-signature-nonce"] = nonce, ["x-acs-version"] = version,
        };
        var signed = string.Join(';', headers.Keys);
        var q = string.Join('&', query.Select(p => $"{Uri.EscapeDataString(p.Key)}={Uri.EscapeDataString(p.Value)}"));
        var canonical = $"POST\n/\n{q}\n{string.Concat(headers.Select(h => $"{h.Key}:{h.Value}\n"))}\n{signed}\n{body}";
        var signature = Hex(HMACSHA256.HashData(Encoding.UTF8.GetBytes(secret), Encoding.UTF8.GetBytes("ACS3-HMAC-SHA256\n" + Sha256(canonical))));
        var r = new HttpRequestMessage(HttpMethod.Post, $"https://{host}/" + (q == "" ? "" : "?" + q));
        foreach (var (k, v) in headers) if (k != "host") r.Headers.TryAddWithoutValidation(k, v);
        r.Headers.TryAddWithoutValidation("Authorization", $"ACS3-HMAC-SHA256 Credential={keyId},SignedHeaders={signed},Signature={signature}");
        return r;
    }

    async Task<BalanceReading> AliyunAsync(ProviderConfig c, ProviderSecret secret, DateTimeOffset now)
    {
        if (secret.KeyId is not { Length: > 0 } id || !id.All(ch => char.IsAsciiLetterOrDigit(ch) || ch == '.')) throw new BalanceException("请填写 AccessKey ID", true);
        var (status, text) = await FetchAsync(AliyunRequest(c.Host!, "QueryAccountBalance", "2017-12-14", [], id, secret.Key, Guid.NewGuid().ToString(), DateTimeOffset.UtcNow));
        var o = Json.Parse(text);
        if (status != 200 || o?.Get("Success")?.ValueKind == JsonValueKind.False)
        {
            // 错误说明里可能带 AccessKey ID，所以只看错误代码。
            var code = o?.Str("Code") ?? "";
            if (code.StartsWith("InvalidAccessKeyId")) throw new BalanceException("AccessKey ID 不存在或已停用", true);
            if (code.StartsWith("SignatureDoesNotMatch") || code.StartsWith("IncompleteSignature")) throw new BalanceException("AccessKey Secret 不正确", true);
            if (code.Contains("NoPermission") || code.Contains("NotAuthorized") || code.Contains("Forbidden"))
                throw new BalanceException("这个 AccessKey 没有查看余额的权限，需要 bss:DescribeAcccount", true);
            if (code.Contains("InvalidTimeStamp")) throw new BalanceException("这台电脑的时间不准，阿里云拒绝了请求");
            if (code.Contains("Throttling")) throw new BalanceException("请求太频繁，稍后自动重试");
            throw HttpFailure(status) ?? new BalanceException("阿里云没有返回余额");
        }
        var d = o?.Get("Data") ?? throw new BalanceException("返回里没有余额");
        return new([new(d.Str("Currency") ?? "CNY", Number(d, "AvailableAmount"))], now);
    }

    // MARK: 腾讯云、火山引擎

    static byte[] Hmac(byte[] key, string data) => HMACSHA256.HashData(key, Encoding.UTF8.GetBytes(data));

    static string CheckId(ProviderSecret secret, string label) =>
        secret.KeyId is { Length: > 0 } id && id.All(ch => char.IsAsciiLetterOrDigit(ch) || ch is '_' or '-' or '=') ? id : throw new BalanceException("请填写 " + label, true);

    /// <summary>腾讯云 API 3.0 签名（TC3-HMAC-SHA256）。</summary>
    public static HttpRequestMessage TencentRequest(string host, string service, string action, string version, string? region, string body, string id, string key, DateTimeOffset now)
    {
        var date = now.UtcDateTime.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        const string signed = "content-type;host;x-tc-action";
        var canonical = $"POST\n/\n\ncontent-type:application/json; charset=utf-8\nhost:{host}\nx-tc-action:{action.ToLowerInvariant()}\n\n{signed}\n{Sha256(body)}";
        var toSign = $"TC3-HMAC-SHA256\n{now.ToUnixTimeSeconds()}\n{date}/{service}/tc3_request\n{Sha256(canonical)}";
        var signing = Hmac(Hmac(Hmac(Encoding.UTF8.GetBytes("TC3" + key), date), service), "tc3_request");
        var r = new HttpRequestMessage(HttpMethod.Post, $"https://{host}/") { Content = new ByteArrayContent(Encoding.UTF8.GetBytes(body)) };
        r.Content.Headers.TryAddWithoutValidation("Content-Type", "application/json; charset=utf-8");
        foreach (var (k, v) in new[] { ("X-TC-Action", action), ("X-TC-Version", version), ("X-TC-Timestamp", now.ToUnixTimeSeconds().ToString()), ("X-TC-Region", region) })
            if (v is not null) r.Headers.TryAddWithoutValidation(k, v);
        r.Headers.TryAddWithoutValidation("Authorization", $"TC3-HMAC-SHA256 Credential={id}/{date}/{service}/tc3_request, SignedHeaders={signed}, Signature={Hex(Hmac(signing, toSign))}");
        return r;
    }

    async Task<BalanceReading> TencentAsync(ProviderConfig c, ProviderSecret secret, DateTimeOffset now)
    {
        var id = CheckId(secret, "SecretId");
        var (status, text) = await FetchAsync(TencentRequest(c.Host!, "billing", "DescribeAccountBalance", "2018-07-09", null, "{}", id, secret.Key, DateTimeOffset.UtcNow));
        var o = Json.Parse(text)?.Get("Response") ?? throw HttpFailure(status) ?? new BalanceException("返回的内容无法识别");
        if (o.Get("Error")?.Str("Code") is { } code)
        {
            if (code.StartsWith("AuthFailure.SignatureExpire")) throw new BalanceException("这台电脑的时间不准，腾讯云拒绝了请求");
            if (code.StartsWith("AuthFailure.Unauthorized") || code.StartsWith("UnauthorizedOperation")) throw new BalanceException("这个密钥没有查看账单的权限", true);
            if (code.StartsWith("AuthFailure")) throw new BalanceException("SecretId 或 SecretKey 不正确", true);
            throw new BalanceException(code.StartsWith("RequestLimitExceeded") ? "请求太频繁，稍后自动重试" : "腾讯云没有返回余额");
        }
        return new([new(c.Unit, Number(o, "RealBalance") / 100)], now); // 单位是分
    }

    /// <summary>火山引擎签名（HMAC-SHA256），流程与 AWS V4 相近。</summary>
    public static HttpRequestMessage VolcengineRequest(string host, string region, string service, SortedDictionary<string, string> query, string id, string key, DateTimeOffset now)
    {
        var stamp = now.UtcDateTime.ToString("yyyyMMdd'T'HHmmss'Z'", CultureInfo.InvariantCulture);
        var (date, body) = (stamp[..8], Sha256("{}"));
        const string signed = "host;x-content-sha256;x-date";
        var q = string.Join('&', query.Select(p => $"{Uri.EscapeDataString(p.Key)}={Uri.EscapeDataString(p.Value)}"));
        var canonical = $"POST\n/\n{q}\nhost:{host}\nx-content-sha256:{body}\nx-date:{stamp}\n\n{signed}\n{body}";
        var scope = $"{date}/{region}/{service}/request";
        var signing = Hmac(Hmac(Hmac(Hmac(Encoding.UTF8.GetBytes(key), date), region), service), "request");
        var r = new HttpRequestMessage(HttpMethod.Post, $"https://{host}/?{q}") { Content = new ByteArrayContent("{}"u8.ToArray()) };
        r.Content.Headers.TryAddWithoutValidation("Content-Type", "application/json; charset=utf-8");
        r.Headers.TryAddWithoutValidation("X-Date", stamp);
        r.Headers.TryAddWithoutValidation("X-Content-Sha256", body);
        r.Headers.TryAddWithoutValidation("Authorization",
            $"HMAC-SHA256 Credential={id}/{scope}, SignedHeaders={signed}, Signature={Hex(Hmac(signing, $"HMAC-SHA256\n{stamp}\n{scope}\n{Sha256(canonical)}"))}");
        return r;
    }

    async Task<BalanceReading> VolcengineAsync(ProviderConfig c, ProviderSecret secret, DateTimeOffset now)
    {
        var id = CheckId(secret, "Access Key ID");
        var (status, text) = await FetchAsync(VolcengineRequest(c.Host!, "cn-beijing", "billing",
            new(StringComparer.Ordinal) { ["Action"] = "QueryBalanceAcct", ["Version"] = "2022-01-01" }, id, secret.Key, DateTimeOffset.UtcNow));
        var o = Json.Parse(text);
        if (o?.Get("ResponseMetadata")?.Get("Error")?.Str("Code") is { } code)
        {
            if (code.Contains("InvalidAccessKey") || code.Contains("Signature") || code.Contains("InvalidCredential")) throw new BalanceException("Access Key 不正确或已停用", true);
            if (code.Contains("AccessDenied") || code.Contains("Permission")) throw new BalanceException("这个 Access Key 没有查看账单的权限", true);
            throw new BalanceException(code.Contains("FlowLimit") ? "请求太频繁，稍后自动重试" : "火山引擎没有返回余额");
        }
        if (HttpFailure(status) is { } f) throw f;
        var d = o?.Get("Result") ?? throw new BalanceException("返回里没有余额");
        return new([new(d.Str("Currency") ?? c.Unit, Number(d, "AvailableBalance"))], now);
    }

    [GeneratedRegex(@"^-?(\d+|\d{1,3}(,\d{3})+)(\.\d+)?$")] private static partial Regex AmountPattern();
    [GeneratedRegex("^[A-Za-z0-9-]+$")] private static partial Regex HeaderPattern();
}
