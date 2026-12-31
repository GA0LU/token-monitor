using System.Text;
using System.Text.Json;
using TokenMonitor.Core;
using Xunit;

public class CoreTests
{
    static readonly DateTimeOffset Now = DateTimeOffset.Parse("2026-12-27T12:00:00Z");

    [Fact]
    public void ClaudeReadsBothWindows()
    {
        var r = ClaudeProvider.Parse("""
            You are currently using your subscription
            Current session: 18% used · resets Dec 27, 9:59pm (Asia/Shanghai)
            Current week (all models): 4.5% used · resets Jan 1 at 3pm (Asia/Shanghai)
            Current week (Opus): 90% used
            """, Now)!;
        Assert.Equal([300, 10080], r.Windows.Select(w => w.Minutes));
        Assert.Equal([82, 95.5], r.Windows.Select(w => w.Remaining));
        Assert.Equal(DateTimeOffset.Parse("2026-12-27T21:59:00+08:00"), r.Windows[0].ResetsAt);
        Assert.Equal(DateTimeOffset.Parse("2027-01-01T15:00:00+08:00"), r.Windows[1].ResetsAt); // 跨年
    }

    [Fact]
    public void ClaudeTimeWithoutDateIsTheNextOne()
    {
        Assert.Equal(DateTimeOffset.Parse("2026-12-28T05:00:00Z"), ClaudeProvider.ResetDate("5am (UTC)", Now));
        Assert.Null(ClaudeProvider.ResetDate("soon", Now));
    }

    [Fact] // Claude Code 2.1.358 未登录时的真实输出
    public void ClaudeSignedOutHasNoReading() => Assert.Null(ClaudeProvider.Parse("Estimated cost:        $0.0000\nUsage:                 0 input, 0 output", Now));

    static JsonElement Element(string json) => JsonDocument.Parse(json).RootElement;

    [Fact]
    public void CodexPrefersTheCodexLimit()
    {
        var r = CodexProvider.Parse(Element("""
            {"rateLimits":{"primary":{"usedPercent":99}},
             "rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1798380000},"secondary":null}}}
            """), Now)!;
        var w = Assert.Single(r.Windows);
        Assert.Equal((88, "5 小时"), (w.Remaining, w.Label));
        Assert.True(w.IsExpired(DateTimeOffset.FromUnixTimeSeconds(1798380000)));
        Assert.Null(CodexProvider.Parse(Element("{}"), Now));
    }

    [Fact]
    public void CodexSignedOutOffersSignIn()
    {
        Assert.Equal(NextStep.SignIn, CodexProvider.Failure("codex account authentication required to read rate limits").Next);
        Assert.Equal(NextStep.Retry, CodexProvider.Failure("network down").Next);
    }

    [Fact] // agy 1.6 的返回格式，数字是编的
    public void GeminiReadsOnlyItsOwnGroup()
    {
        var r = GeminiProvider.Parse(File.ReadAllText("gemini-usage.json"), Now, "x")!;
        Assert.Equal([300, 10080], r.Windows.Select(w => w.Minutes));
        Assert.Equal(100, r.Windows[0].Remaining);
        Assert.Equal(81.25, r.Windows[1].Remaining);
        Assert.Equal(DateTimeOffset.Parse("2027-01-02T08:00:00Z"), r.Windows[1].ResetsAt);
    }

    [Fact]
    public async Task GeminiReadsPowerShellUtf16File()
    {
        var file = Path.GetTempFileName();
        var mode = GeminiMode.File;
        var provider = new GeminiProvider(() => mode, file);
        await File.WriteAllTextAsync(file, File.ReadAllText("gemini-usage.json"), Encoding.Unicode);
        Assert.Equal(2, (await provider.ReadAsync(default)).Windows.Count);
        File.Delete(file);
        Assert.Equal(NextStep.CopyCommand, (await Assert.ThrowsAsync<LimitException>(() => provider.ReadAsync(default))).Next);
        mode = GeminiMode.Off;
        Assert.Equal(NextStep.Enable, (await Assert.ThrowsAsync<LimitException>(() => provider.ReadAsync(default))).Next);
    }

    static byte[] Grok(float? used, uint reset)
    {
        var period = new List<byte> { 0x08 };
        for (var v = reset; ; v >>= 7) { if (v < 0x80) { period.Add((byte)v); break; } period.Add((byte)(v & 0x7f | 0x80)); }
        var config = new List<byte>();
        if (used is { } u) { config.Add(0x0d); config.AddRange(BitConverter.GetBytes(u)); }
        config.Add(0x2a); config.Add((byte)period.Count); config.AddRange(period);
        return [0x0a, (byte)config.Count, .. config];
    }

    [Fact]
    public void GrokReadsWeeklyLimit()
    {
        var later = (uint)Now.AddDays(3).ToUnixTimeSeconds();
        byte[] m = Grok(7, later);
        Assert.Equal(m, Proto.GrpcWebMessage([0, 0, 0, 0, (byte)m.Length, .. m, 0x80, 0, 0, 0, 0]));
        var w = Assert.Single(GrokProvider.Parse(m, Now)!.Windows);
        Assert.Equal((93, 10080, later), (w.Remaining, w.Minutes, (uint)w.ResetsAt!.Value.ToUnixTimeSeconds()));
        Assert.Equal(100, GrokProvider.Parse(Grok(null, later), Now)!.Windows[0].Remaining); // 0% 会被省略
        Assert.Null(GrokProvider.Parse(Grok(null, 1000), Now)); // 周期已过又没有百分比，不能当成 0
        Assert.Null(Proto.GrpcWebMessage([0x80, 0, 0, 0, 1, 0]));
        Assert.Null(Proto.GrpcWebMessage([0, 0, 0, 0, 9, 1]));
    }

    [Fact]
    public void GrokTokenPrefersNewSignIn()
    {
        Assert.Equal("new", GrokProvider.Token("""{"a-old":{"key":"old"},"https://auth.x.ai::1":{"key":"new"}}"""));
        Assert.Null(GrokProvider.Token("broken"));
    }

    [Fact]
    public void ClaudeControlAnswerAndCache()
    {
        const string limits = """{"five_hour":{"utilization":18.5,"resets_at":"2026-12-27T15:00:00+00:00"},"seven_day":{"utilization":5,"resets_at":null},"seven_day_opus":null}""";
        var r = ClaudeProvider.ParseWindows(Element(limits), Now, "x")!;
        Assert.Equal([81.5, 95], r.Windows.Select(w => w.Remaining));
        Assert.Equal(Now.AddHours(3), r.Windows[0].ResetsAt);
        Assert.Null(ClaudeProvider.ParseWindows(Element("{}"), Now, "x"));

        string Cache(DateTimeOffset at) =>
            """{"oauthAccount":{},"cachedUsageUtilization":{"fetchedAtMs":""" + at.ToUnixTimeMilliseconds() + ",\"utilization\":" + limits + "}}";
        Assert.Equal(Now.AddHours(-2), ClaudeProvider.ParseCache(Cache(Now.AddHours(-2)), Now)!.ObservedAt);
        Assert.Null(ClaudeProvider.ParseCache(Cache(Now.AddDays(-2)), Now));
        Assert.Null(ClaudeProvider.ParseCache("{}", Now));
    }

    [Fact] // 订阅账号的输出格式，数字是编的
    public void ClaudeRealText() => Assert.Equal([88, 95], ClaudeProvider.Parse(
        "Current session: 12% used · 1h 16m of 5h · resets Dec 27 at 6:30am (America/New_York)\nCurrent week (all models): 5% used · day 3 of 7 · resets Dec 31 at 10am (America/New_York)\n  59%  Start fresh", Now)!.Windows.Select(w => w.Remaining));

    [Fact]
    public void GrokCliBilling()
    {
        var r = GrokProvider.ParseBilling(Element("""{"config":{"creditUsagePercent":42.5,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2026-12-30T00:00:00Z"}}}"""), Now)!;
        Assert.Equal((57.5, 10080), (r.Windows[0].Remaining, r.Windows[0].Minutes));
        Assert.Equal(100, GrokProvider.ParseBilling(Element("""{"result":{"config":{"currentPeriod":{"end":"2026-12-30T00:00:00Z"}}}}"""), Now)!.Windows[0].Remaining);
        Assert.Null(GrokProvider.ParseBilling(Element("""{"config":{}}"""), Now));
        Assert.Equal(NextStep.SignIn, GrokProvider.Failure(Element("""{"code":-32000,"message":"Authentication required"}""")).Next);
        Assert.Equal(NextStep.Retry, GrokProvider.Failure(Element("""{"code":-32603,"message":"x","data":"HTTP 500"}""")).Next);
    }

    [Fact]
    public void DetailsHideSecrets()
    {
        var d = new LimitException("x", detail: "user me.x@mail.com token eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.abc exit 2").Detail!;
        Assert.DoesNotContain("mail.com", d);
        Assert.DoesNotContain("eyJ", d);
        Assert.Contains("exit 2", d);
    }

    [Fact]
    public void ResetBar()
    {
        LimitWindow W(int minutes, double secondsLeft) => new(minutes, 10, Now.AddSeconds(secondsLeft));
        Assert.Equal([5, 7, 1, 1], new[] { 300, 10080, 43200, 1440 }.Select(m => W(m, 60).TimeSegments));
        Assert.Equal([1, 1, 0.5, 0, 0], Enumerable.Range(0, 5).Select(i => W(300, 9000).SegmentFill(i, Now)));
        Assert.Null(W(300, 0).TimeFraction(Now));
        Assert.Equal(1, W(300, 18030).TimeFraction(Now));
    }

    [Fact]
    public void ClaudeApiKeyIsNotASubscription()
    {
        Assert.Contains("API", ClaudeProvider.Failure(Element("""{"loggedIn":true,"authMethod":"api_key"}"""), "").Message);
        Assert.Equal(NextStep.Retry, ClaudeProvider.Failure(Element("""{"loggedIn":true,"authMethod":"claude.ai"}"""), "").Next);
        Assert.Equal(NextStep.SignIn, ClaudeProvider.Failure(Element("""{"loggedIn":false}"""), "").Next);
        Assert.Equal([true, true, false, false], new[] { "ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CONFIG_DIR", "HTTPS_PROXY" }.Select(ClaudeProvider.IsClaudeVariable));
    }

    [Fact]
    public void GeminiFailuresSayWhy()
    {
        Assert.Equal(NextStep.Update, GeminiProvider.Failure(new(2, "", "unknown command"), "1.4.7").Next);
        Assert.Equal(NextStep.SignIn, GeminiProvider.Failure(new(1, """{"status":"ERROR"}""", "Error: authentication required. Run 'agy' to log in"), "1.6.7").Next);
        var e = GeminiProvider.Failure(new(0, """{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Other","buckets":[{"id":"3p-5h","window":"5h","remaining_fraction":1}]}]}}}""", ""), "1.6.7");
        Assert.Contains("3p-5h", e.Detail);
        // 编号变了，但组名和窗口还认得出
        var r = GeminiProvider.Parse("""{"command":{"name":"usage","data":{"groups":[{"name":"Claude","buckets":[{"id":"a","window":"5h","remaining_fraction":0.1}]},{"name":"Gemini Models","buckets":[{"id":"b","window":"5h","remaining_fraction":0.5}]}]}}}""", Now, "x")!;
        Assert.Equal(50, Assert.Single(r.Windows).Remaining);
    }

    [Fact] // Windows 上官方工具的返回格式，数字是编的
    public void RealWindowsAnswers()
    {
        var g = GrokProvider.ParseUsage(Element("""{"kind":"planUsage","plan":"Premium","period":"weekly","usedPercent":3.25,"resetsAtMs":1799280000000,"onDemand":{"mode":"unlimited","usedCents":0},"partialFailure":null}"""), Now)!;
        Assert.Equal((10080, 96.75), (g.Windows[0].Minutes, Math.Round(g.Windows[0].Remaining, 4)));
        Assert.Equal(DateTimeOffset.FromUnixTimeMilliseconds(1799280000000), g.Windows[0].ResetsAt);
        Assert.Equal(NextStep.SignIn, GeminiProvider.Failure(new(1, "", "Please sign in to view account usage"), "1.6.7").Next);
        var status = Element("""{"loggedIn":true,"authMethod":"claude.ai"}""");
        Assert.Equal(NextStep.Update, ClaudeProvider.Failure(status, "", outdated: true).Next);
        Assert.NotNull(ClaudeProvider.Failure(status, "", answered: true).Pause);
    }
}
