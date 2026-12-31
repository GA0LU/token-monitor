using System.Net;
using System.Text;
using System.Text.Json;
using TokenMonitor.Core;
using Xunit;

/// <summary>全部用官方文档里的示例或编造的数据，不联网，不用真实密钥。</summary>
public class BalanceTests
{
    static readonly DateTimeOffset Now = DateTimeOffset.Parse("2026-12-27T12:00:00Z");

    sealed class Server(Func<HttpRequestMessage, (int, string)> answer) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken ct)
        {
            var (status, body) = answer(r);
            return Task.FromResult(new HttpResponseMessage((HttpStatusCode)status) { Content = new StringContent(body, Encoding.UTF8) });
        }
    }

    static ProviderConfig Config(ProviderKind kind) => new(Guid.NewGuid(), kind, "x") { LowLine = 10 };

    static Task<BalanceReading> Read(ProviderConfig c, string body, int status = 200, ProviderSecret? secret = null)
    {
        secret ??= new("sk-test");
        return new BalanceClient(new Server(r =>
        {
            Assert.Equal(("https", c.Host), (r.RequestUri!.Scheme, r.RequestUri.Host));
            Assert.DoesNotContain(secret.Key, r.RequestUri.ToString()); // 密钥不能进地址
            return (status, body);
        })).ReadAsync(c, secret, Now);
    }
    static Task<BalanceException> Fails(ProviderConfig c, string body, int status = 200, ProviderSecret? secret = null) =>
        Assert.ThrowsAsync<BalanceException>(() => Read(c, body, status, secret));

    [Fact]
    public async Task DeepSeek()
    {
        var c = Config(ProviderKind.DeepSeek);
        var r = await Read(c, """{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"0.00"},{"currency":"CNY","total_balance":"110.00"}]}""");
        Assert.Equal([new Money("CNY", 110)], r.Amounts);
        var two = await Read(c, """{"is_available":false,"balance_infos":[{"currency":"CNY","total_balance":"1"},{"currency":"USD","total_balance":"2"}]}""");
        Assert.Equal(2, two.Amounts.Count); // 不同币种分开，不相加
        Assert.Equal(BalanceLevel.Empty, new ProviderBalance(c, two, null, null).Level);
        await Fails(c, "{}");
    }

    [Fact]
    public async Task KimiAndSiliconFlow()
    {
        const string body = """{"code":0,"data":{"available_balance":49.58894},"status":true}""";
        var c = Config(ProviderKind.Kimi);
        Assert.Equal(new Money("CNY", 49.58894), (await Read(c, body)).Main);
        var global = c with { Region = ProviderRegion.Global };
        Assert.Equal("api.moonshot.ai", global.Host);
        Assert.Equal("USD", (await Read(global, body)).Main.Currency);
        Assert.DoesNotContain("sk-test", (await Fails(c, """{"code":5,"message":"bad sk-test"}""")).Message);
        Assert.Equal(new Money("USD", 88.88), (await Read(Config(ProviderKind.SiliconFlow) with { Currency = "USD" }, """{"code":20000,"data":{"totalBalance":"88.88"}}""")).Main);
    }

    [Fact]
    public async Task OpenRouter()
    {
        var c = Config(ProviderKind.OpenRouter);
        var r = await Read(c, """{"data":{"limit":100,"limit_remaining":74.5,"usage":25.5,"usage_daily":1.5,"usage_weekly":9,"is_management_key":false}}""");
        Assert.Equal(new Money("USD", 74.5, 25.5, 100), r.Main);
        Assert.Equal(0.745, new ProviderBalance(c, r, null, null).Fraction);
        Assert.Equal("今天花费 $1.50", new ProviderBalance(c, r, null, null).SpendText(Now));
        Assert.Equal("无上限", new ProviderBalance(c, await Read(c, """{"data":{"limit":null,"limit_remaining":null,"usage":3}}"""), null, null).AmountText);
        await Fails(c, """{"data":{"label":"x"}}"""); // 字段缺失不等于无上限
        var client = new BalanceClient(new Server(q => (200, q.RequestUri!.AbsolutePath.EndsWith("credits")
            ? """{"data":{"total_credits":100.5,"total_usage":25.75}}""" : """{"data":{"is_management_key":true,"limit":null}}""")));
        Assert.Equal(new Money("USD", 74.75), (await client.ReadAsync(c, new("k"), Now)).Main);
    }

    [Fact]
    public async Task Aliyun()
    {
        var c = Config(ProviderKind.Aliyun);
        var s = new ProviderSecret("SECRETVALUE", "LTAIEXAMPLE");
        Assert.Equal(new Money("CNY", 10000.5), (await Read(c, """{"Code":"200","Success":true,"Data":{"AvailableAmount":"10,000.50","Currency":"CNY"}}""", secret: s)).Main);
        foreach (var (code, text) in new[] { ("InvalidAccessKeyId.NotFound", "ID"), ("SignatureDoesNotMatch", "Secret"), ("NoPermission", "权限") })
        {
            var e = await Fails(c, $$"""{"Code":"{{code}}","Message":"LTAIEXAMPLE bad"}""", 403, s);
            Assert.True(e.NeedsKey);
            Assert.Contains(text, e.Message);
            Assert.DoesNotContain("LTAIEXAMPLE", e.Message);
        }
        Assert.True((await Fails(c, "{}")).NeedsKey);
    }

    [Fact] // 阿里云官方文档给出的签名示例
    public void AliyunSignatureVector()
    {
        var r = BalanceClient.AliyunRequest("ecs.cn-shanghai.aliyuncs.com", "RunInstances", "2014-05-26",
            new() { ["ImageId"] = "win2019_1809_x64_dtc_zh-cn_40G_alibase_20230811.vhd", ["RegionId"] = "cn-shanghai" },
            "YourAccessKeyId", "YourAccessKeySecret", "3156853299f313e23d1673dc12e1703d", DateTimeOffset.Parse("2023-10-26T10:22:32Z"));
        Assert.EndsWith("Signature=06563a9e1b43f5dfe96b81484da74bceab24a1d853912eee15083a6f0f3283c0", r.Headers.GetValues("Authorization").Single());
    }

    [Fact]
    public async Task Custom()
    {
        const string body = """{"ok":true,"id":"abc","data":{"left.cents":"1250","list":[{"n":3}],"max":5000}}""";
        Assert.Equal(["data.left~1cents", "data.list.0.n", "data.max"], BalanceClient.NumericFields(JsonDocument.Parse(body).RootElement).Select(f => f.Path));
        var c = Config(ProviderKind.Custom) with { Custom = new("https://api.example.com/v1/me", "X-Key", "", "data.left~1cents", null, "data.max", 0.01) };
        var client = new BalanceClient(new Server(r => { Assert.Equal("k", r.Headers.GetValues("X-Key").Single()); return (200, body); }));
        Assert.Equal(new Money("CNY", 12.5, null, 50), (await client.ReadAsync(c, new("k"), Now)).Main);
        await Fails(c with { Custom = c.Custom with { RemainingPath = "data.gone" } }, body); // 字段消失要报错，不是 0
        foreach (var bad in new[] { "http://a.com", "https://u:p@a.com", "ftp://a.com", "https://", "a.com" }) Assert.Null(BalanceClient.CustomUrl(bad));
        await Fails(c with { Custom = c.Custom with { Header = "X: y\r\nZ" } }, body);
    }

    [Fact]
    public async Task ErrorsNeverShowTheKey()
    {
        foreach (var (status, needsKey) in new[] { (401, true), (403, true), (429, false), (500, false), (302, false) })
        {
            var e = await Fails(Config(ProviderKind.DeepSeek), "sk-test", status);
            Assert.Equal(needsKey, e.NeedsKey);
            Assert.DoesNotContain("sk-test", e.Message);
        }
        await Fails(Config(ProviderKind.DeepSeek), "<html>");
        Assert.DoesNotContain("sk-test", new ProviderSecret("sk-test").ToString());
    }

    [Fact]
    public void SpendIsEstimatedFromDrops()
    {
        var l = new SpendLedger();
        var id = Guid.NewGuid();
        var noon = new DateTimeOffset(new DateTime(2026, 12, 27, 12, 0, 0, DateTimeKind.Local));
        void At(double hours, double v, string currency = "CNY") => l.Record(id, new(currency, v), noon.AddHours(hours));
        At(-26, 100); At(-25, 90); // 昨天花 10
        At(-1, 85); At(-0.5, 185); At(0, 180); // 今天花 5，充值 100 不算，再花 5
        Assert.Equal(new SpendEstimate(noon.AddHours(-26), 10, 20), l.Estimate(id, noon));
        l = JsonSerializer.Deserialize<SpendLedger>(JsonSerializer.Serialize(l))!; // 重新打开后还在
        Assert.Equal(20, l.Estimate(id, noon)!.Last7Days);
        Assert.Equal(0, l.Estimate(id, noon.AddDays(7))!.Last7Days);
        At(1, 20, "USD"); // 币种变了要重新开始
        Assert.Equal(0, l.Estimate(id, noon)!.Today);
    }

    [Fact]
    public void LevelsAndFormat()
    {
        BalanceLevel Level(double left, double? low = 10) => new ProviderBalance(Config(ProviderKind.DeepSeek) with { LowLine = low }, new([new("CNY", left)], Now), null, null).Level;
        Assert.Equal([BalanceLevel.Normal, BalanceLevel.Low, BalanceLevel.Empty, BalanceLevel.Empty, BalanceLevel.Normal], [Level(20), Level(9), Level(0), Level(-1), Level(1, null)]);
        Assert.Null(new ProviderBalance(Config(ProviderKind.DeepSeek), new([new("CNY", 5)], Now), null, null).Fraction);
        Assert.Equal(["¥86.20", "-$1,234.50", "$0.0012", "JP¥1,200", "KRW 3.00"],
            [Money.Format(86.2, "CNY"), Money.Format(-1234.5, "USD"), Money.Format(0.0012, "USD"), Money.Format(1200, "JPY"), Money.Format(3, "KRW")]);
        // 设置要能原样存取
        var c = Config(ProviderKind.Custom) with { Custom = new("https://a.com"), LowLine = null };
        Assert.Equal(c, JsonSerializer.Deserialize<ProviderConfig>(JsonSerializer.Serialize(c)));
    }

    static async Task Expect(ProviderKind kind, string body, Money money, ProviderSecret? secret = null, ProviderConfig? config = null) =>
        Assert.Equal(money, (await Read(config ?? Config(kind), body, secret: secret)).Main);

    [Fact]
    public async Task SimpleBalances()
    {
        await Expect(ProviderKind.StepFun, """{"object":"account","balance":12.5}""", new("USD", 12.5), config: Config(ProviderKind.StepFun) with { Currency = "USD" });
        await Expect(ProviderKind.MiniMax, """{"available_amount":"9.90","currency":"CNY","base_resp":{"status_code":0}}""", new("CNY", 9.9));
        await Expect(ProviderKind.Novita, """{"availableBalance":"123400"}""", new("USD", 12.34));
        await Expect(ProviderKind.VercelGateway, """{"balance":"95.50","total_used":"4.50"}""", new("USD", 95.5, 4.5));
        await Expect(ProviderKind.Fal, """{"username":"x","credits":{"current_balance":24.5,"currency":"USD"}}""", new("USD", 24.5));
        await Expect(ProviderKind.Venice, """{"balances":{"usd":10.5,"diem":3},"diemEpochAllocation":100}""", new("USD", 10.5));
        await Expect(ProviderKind.Venice, """{"balances":{"usd":null,"diem":90},"diemEpochAllocation":100}""", new("DIEM", 90, null, 100));
        await Expect(ProviderKind.Poe, """{"current_point_balance":295932}""", new("积分", 295932));
        await Expect(ProviderKind.ElevenLabs, """{"character_count":2500,"character_limit":10000,"next_character_count_reset_unix":1798761600}""", new("字符", 7500, 2500, 10000));
        await Expect(ProviderKind.XaiApi, """{"changes":[],"total":{"val":"-1050"}}""", new("USD", 10.5), new("k", "team-1"));
        await Expect(ProviderKind.StepPlan, """{"quota":{"credit_buckets":[{"total":100,"remaining":40,"expires_at_ms":1798800000000},{"total":50,"remaining":50,"expires_at_ms":1798000000000}]}}""", new("额度", 40, null, 100));
        await Expect(ProviderKind.MistralCosts, """{"limits":{"currency":"EUR","completion":{"usage":3.2,"usage_limit":null}}}""", new("EUR", null, 3.2));
        await Expect(ProviderKind.TogetherCosts, """{"data":[{"line_items":[{"cost":"1.25"},{"cost":"0.50"}]}],"next_cursor":null}""", new("USD", null, 1.75));
        await Expect(ProviderKind.LiteLlm, """{"info":{"spend":1.5,"max_budget":10}}""", new("USD", 8.5, 1.5, 10), config: Config(ProviderKind.LiteLlm) with { Custom = new("https://llm.example.com/v1/") });
        await Fails(Config(ProviderKind.XaiApi), "{}"); // 没填 Team ID
        Assert.Equal("295,932 积分", Money.Format(295932, "积分"));
    }

    [Fact]
    public async Task HeadersPerProvider()
    {
        async Task<string> Header(ProviderKind kind, string name)
        {
            var seen = "";
            var client = new BalanceClient(new Server(r => { seen = r.Headers.TryGetValues(name, out var v) ? v.Single() : ""; return (500, ""); }));
            await Assert.ThrowsAsync<BalanceException>(() => client.ReadAsync(Config(kind), new("k"), Now));
            return seen;
        }
        Assert.Equal("Key k", await Header(ProviderKind.Fal, "Authorization"));
        Assert.Equal("k", await Header(ProviderKind.GlmPlan, "Authorization"));
        Assert.Equal("k", await Header(ProviderKind.ElevenLabs, "xi-api-key"));
        Assert.Equal("", await Header(ProviderKind.ElevenLabs, "Authorization"));
        Assert.Equal("k", await Header(ProviderKind.ClaudeCosts, "x-api-key"));
    }

    [Fact]
    public async Task MonthlyCostsAddUpAllPages()
    {
        var client = new BalanceClient(new Server(r => (200, r.RequestUri!.Query.Contains("page=p2")
            ? """{"data":[{"results":[{"amount":{"value":0.5,"currency":"usd"}}]}],"has_more":false}"""
            : """{"data":[{"results":[{"amount":{"value":1,"currency":"usd"}},{"amount":{"value":2,"currency":"usd"}}]},{"results":[]}],"has_more":true,"next_page":"p2"}""")));
        var c = Config(ProviderKind.OpenAiCosts);
        var r = await client.ReadAsync(c, new("k"), Now);
        Assert.Equal("本月已用 $3.50", new ProviderBalance(c, r, null, null).AmountText);
        Assert.Equal(BalanceLevel.Normal, new ProviderBalance(c, r, null, null).Level);
        await Expect(ProviderKind.ClaudeCosts, """{"data":[{"cost":{"amount":"123.45","currency":"USD"}}],"has_more":false}""", new("USD", null, 1.2345));
        Assert.Contains("Admin Key", (await Fails(c, "{}", 401)).Message); // 用错密钥种类时说明要哪一种
    }

    [Fact]
    public async Task PlansShowTwoWindows()
    {
        async Task Check(ProviderKind kind, string body, double five, double week)
        {
            var w = (await Read(Config(kind), body)).Windows;
            Assert.Equal([(300, five), (10080, week)], w.Select(x => (x.Minutes, x.Remaining)));
            Assert.All(w, x => Assert.NotNull(x.ResetsAt));
        }
        await Check(ProviderKind.KimiCode, """{"usage":{"limit":"100","used":"20","remaining":"80","resetTime":"2026-12-30T00:00:00Z"},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"50","remaining":"45","resetTime":"2026-12-27T15:00:00Z"}}]}""", 90, 80);
        await Check(ProviderKind.GlmPlan, """{"code":200,"success":true,"data":{"limits":[{"type":"TIME_LIMIT","unit":5,"number":1,"percentage":50},{"type":"TOKENS_LIMIT","unit":6,"number":1,"percentage":30,"nextResetTime":1798600000000},{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":10,"nextResetTime":1798400000000}]}}""", 90, 70);
        await Check(ProviderKind.MiniMaxPlan, """{"model_remains":[{"current_interval_used_percent":"8%","current_weekly_used_percent":"5%","end_time":1798400000000,"weekly_end_time":1798600000000},{"current_interval_used_percent":"12%","current_weekly_used_percent":"3%","end_time":1798400000000,"weekly_end_time":1798600000000}],"base_resp":{"status_code":0}}""", 88, 95);
        await Check(ProviderKind.KimiCode, """{"usages":{"limit_5h":{"used_ratio":0.25,"reset_time":"2026-12-27T15:00:00Z"},"limit_7d":{"used_ratio":0.5,"reset_time":"2026-12-30T00:00:00Z"}}}""", 75, 50);
        await Fails(Config(ProviderKind.GlmPlan), """{"data":{"limits":[]}}""");
        Assert.True((await Fails(Config(ProviderKind.GlmPlan), """{"code":401,"msg":"x","success":false}""")).NeedsKey); // HTTP 仍是 200
        Assert.True((await Fails(Config(ProviderKind.MiniMaxPlan), """{"base_resp":{"status_code":1016}}""")).NeedsKey);
    }

    [Fact]
    public async Task Relay()
    {
        foreach (var (typed, root) in new[] { ("https://a.com/", "https://a.com"), ("https://a.com/v1", "https://a.com"), ("https://a.com:8443/sub/v1/", "https://a.com:8443/sub"), ("http://localhost:3000/v1", "http://localhost:3000") })
            Assert.Equal(root, BalanceClient.SiteRoot(typed));
        Assert.Null(BalanceClient.SiteRoot("http://a.com"));
        var c = Config(ProviderKind.NewApi) with { Currency = "USD", Custom = new("https://relay.example.com/v1", Multiplier: 1 / 500000.0) };
        await Expect(ProviderKind.NewApi, """{"code":true,"data":{"total_granted":1000000,"total_used":250000,"total_available":750000,"unlimited_quota":false}}""", new("USD", 1.5, 0.5, 2), config: c);
        var old = new BalanceClient(new Server(r => r.RequestUri!.AbsolutePath switch
        {
            "/v1/dashboard/billing/subscription" => (200, """{"hard_limit_usd":20}"""),
            "/v1/dashboard/billing/usage" => (200, """{"total_usage":450}"""),
            _ => (404, ""),
        }));
        Assert.Equal(new Money("USD", 15.5, 4.5, 20), (await old.ReadAsync(c, new("k"), Now)).Main);
    }

    [Fact]
    public async Task Clouds()
    {
        var s = new ProviderSecret("SECRETVALUE", "AKIDEXAMPLE");
        await Expect(ProviderKind.TencentCloud, """{"Response":{"RealBalance":12345,"RequestId":"x"}}""", new("CNY", 123.45), s);
        Assert.True((await Fails(Config(ProviderKind.TencentCloud), """{"Response":{"Error":{"Code":"AuthFailure.SecretIdNotFound","Message":"AKIDEXAMPLE"}}}""", 200, s)).NeedsKey);
        await Expect(ProviderKind.Volcengine, """{"ResponseMetadata":{},"Result":{"AvailableBalance":"88.80"}}""", new("CNY", 88.8), s);
        Assert.True((await Fails(Config(ProviderKind.Volcengine), """{"ResponseMetadata":{"Error":{"Code":"InvalidAccessKey"}}}""", 401, s)).NeedsKey);
    }

    [Fact] // 腾讯云官方文档给出的签名示例，密钥是文档里打了星号的占位
    public void TencentSignatureVector()
    {
        var r = BalanceClient.TencentRequest("cvm.tencentcloudapi.com", "cvm", "DescribeInstances", "2017-03-12", "ap-guangzhou",
            """{"Limit": 1, "Filters": [{"Values": ["\u672a\u547d\u540d"], "Name": "instance-name"}]}""", "AKID", new string('*', 32), DateTimeOffset.FromUnixTimeSeconds(1551113065));
        Assert.EndsWith("Signature=10b1a37a7301a02ca19a647ad722d5e43b4b3cff309d421d85b46093f6ab6c4f", r.Headers.GetValues("Authorization").Single());
    }

    [Fact]
    public async Task ManualEntry()
    {
        var c = Config(ProviderKind.Manual) with { Brand = "groq", Currency = "EUR", Manual = new(18.5, 25, Now.AddDays(-3), Now.AddDays(5), Now.AddDays(-5)) };
        var r = await new BalanceClient(new Server(_ => throw new InvalidOperationException("不能联网"))).ReadAsync(c, new(""), Now);
        Assert.Equal((new Money("EUR", 18.5, null, 25), Now.AddDays(-3)), (r.Main, r.ObservedAt));
        Assert.Equal(0.5, c.Manual!.TimeFraction(Now));
        Assert.True(c.Manual.IsExpired(Now.AddDays(6)));
        Assert.Equal("Groq", c.Info.Name);
        Assert.Equal(c, JsonSerializer.Deserialize<ProviderConfig>(JsonSerializer.Serialize(c)));
    }

    [Fact]
    public void CatalogIsComplete()
    {
        foreach (var kind in Enum.GetValues<ProviderKind>())
        {
            var c = Config(kind);
            Assert.Equal(kind, c.Info.Kind);
            if (!c.HasUrl && kind != ProviderKind.Manual) Assert.NotNull(c.Host);
        }
        Assert.Equal(ProviderKind.Volcengine, Catalog.Search("豆包").First().Kind);
        Assert.Equal(ProviderKind.Aliyun, Catalog.Search("Qwen").First().Kind);
        Assert.Contains(Catalog.Search("glm"), i => i.Kind == ProviderKind.GlmPlan);
        Assert.Equal([ProviderKind.Custom, ProviderKind.Manual], Catalog.Search("没有这一家").Select(i => i.Kind));
    }
}
