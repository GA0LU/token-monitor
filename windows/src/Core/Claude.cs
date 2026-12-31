using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace TokenMonitor.Core;

/// <summary>
/// 向官方 Claude Code 查询额度。不调用模型，不消耗额度，也不读取它的登录令牌。
/// 新旧版本的回答方式不同，依次试：get_usage 控制请求、/usage 文本、Claude Code 自己缓存的上次额度。
/// </summary>
public sealed partial class ClaudeProvider : ILimitProvider
{
    public static string? FindBinary() => Cli.Find("claude", [Path.Combine(Cli.Home, ".local", "bin", "claude.exe"), .. Bundled()]);

    /// <summary>Claude 桌面版自带的 Claude Code，取最新版本。第一个位置在 Windows 上核对过。</summary>
    static IEnumerable<string> Bundled()
    {
        var data = Path.Combine(Cli.LocalAppData, "Claude-Data");
        var roots = (Directory.Exists(data) ? Directory.GetDirectories(data) : []).Append(Path.Combine(Cli.AppData, "Claude"))
            .Select(d => Path.Combine(d, "claude-code")).Where(Directory.Exists);
        return roots.SelectMany(Directory.GetDirectories)
            .OrderByDescending(d => Version.TryParse(Path.GetFileName(d), out var v) ? v : new Version(0, 0))
            // Mac 版的版本目录下还有一层，两种都找。
            .SelectMany(d => Directory.GetDirectories(d).Prepend(d)).Select(d => Path.Combine(d, "claude.exe")).ToArray();
    }

    public async Task<LimitReading> ReadAsync(CancellationToken ct)
    {
        var binary = FindBinary() ?? throw new LimitException("没有找到 Claude Code", NextStep.Install);
        // npm 装的可能很旧；Claude 桌面版自带的通常较新，用的是同一个登录。
        LimitException? failed = null;
        var answered = false; // 查询本身成功，只是没有数字
        foreach (var tool in Bundled().Where(File.Exists).Prepend(binary).Distinct(StringComparer.OrdinalIgnoreCase).Take(2))
        {
            try
            {
                var answer = await AskAsync(tool, true, ct);
                if (answer.Reading is { } fresh) return fresh;
                if (answer.Available) { answered = true; failed = new("", detail: $"plan={answer.Plan}"); break; }
                // 用户设置里的 env 也可能指定了 API 密钥或中转地址，再不带它试一次。
                answer = await AskAsync(tool, false, ct);
                if (answer.Reading is { } clean) return clean;
                answered = answer.Available;
                failed = new("", detail: $"plan={answer.Plan}");
                break;
            }
            catch (LimitException e)
            {
                failed ??= e;
                if (e.Next != NextStep.Update) break;
            }
        }

        var text = "";
        if (!answered) // 查询成功却没有数字时，/usage 走的是同一个接口，再问只会加重限流
            try
            {
                var r = await Cli.RunAsync(Info(binary, "-p", "/usage", "--output-format", "json", "--no-session-persistence"), "Claude Code", TimeSpan.FromSeconds(60), ct);
                text = Json.Parse(r.Output)?.Str("result") ?? r.Error;
                if (Parse(text, DateTimeOffset.Now) is { } reading) return reading;
            }
            catch (LimitException e) { failed ??= e; }

        if (Cached() is { } cached) return cached;
        var status = Json.Parse((await Cli.RunAsync(Info(binary, "auth", "status"), "Claude Code", TimeSpan.FromSeconds(20), ct)).Output);
        var version = "";
        try { version = (await Cli.RunAsync(Info(binary, "--version"), "Claude Code", TimeSpan.FromSeconds(15), ct)).Output.Trim(); } catch (LimitException) { }
        throw Failure(status, $"版本 {version}，{failed?.Message} {failed?.Detail} /usage: {text}", failed?.Next == NextStep.Update, answered);
    }

    public static LimitException Failure(JsonElement? status, string detail, bool outdated = false, bool answered = false)
    {
        if (status?.Get("loggedIn")?.ValueKind != JsonValueKind.True) return new("请用订阅账号登录", NextStep.SignIn, detail);
        var method = status.Value.Str("authMethod");
        if (method != "claude.ai") return new("用的是 API 密钥，非订阅", NextStep.SignIn, $"authMethod={method}，{detail}");
        if (outdated) return new("Claude Code 版本太旧", NextStep.Update, detail);
        // 登录已失效和被限流时返回一样，分不出来。
        return answered ? new("被限流或登录已失效", NextStep.SignIn, detail) { Pause = TimeSpan.FromMinutes(60) }
            : new("没有返回额度，请检查网络", detail: detail);
    }

    /// <summary>
    /// 去掉 API 密钥、令牌和中转地址这类变量。带着它们时 Claude Code 会说已登录，却改按 API 计费，查不到订阅额度。
    /// </summary>
    static ProcessStartInfo Info(string binary, params string[] args)
    {
        var info = Cli.StartInfo(binary, args);
        foreach (var name in info.Environment.Keys.Where(IsClaudeVariable).ToArray()) info.Environment.Remove(name);
        return info;
    }

    public static bool IsClaudeVariable(string name) =>
        (name.StartsWith("ANTHROPIC", StringComparison.OrdinalIgnoreCase) || name.StartsWith("CLAUDE", StringComparison.OrdinalIgnoreCase))
        // 前一个决定登录信息的位置；后一个是 Git Bash 的位置，没有它 Claude Code 可能启动不了。
        && !name.Equals("CLAUDE_CONFIG_DIR", StringComparison.OrdinalIgnoreCase) && !name.Equals("CLAUDE_CODE_GIT_BASH_PATH", StringComparison.OrdinalIgnoreCase);

    sealed record Answer(LimitReading? Reading, string? Plan, bool Available);

    static Task<Answer> AskAsync(string binary, bool userSettings, CancellationToken ct)
    {
        string[] args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence", "--strict-mcp-config"];
        return Cli.TalkAsync<Answer>(Info(binary, userSettings ? args : [.. args, "--setting-sources", "project"]), "Claude Code",
            """{"type":"control_request","request_id":"usage","request":{"subtype":"get_usage","skip_behaviors":true}}""",
            TimeSpan.FromSeconds(30), (o, _) =>
            {
                if (o.Str("type") != "control_response" || o.Get("response") is not { } r) return Task.FromResult<Answer?>(null);
                if (r.Get("response") is not { } usage) throw new LimitException("get_usage 失败", r.Str("error")?.Contains("Unsupported") == true ? NextStep.Update : NextStep.Retry, r.Str("error"));
                return Task.FromResult<Answer?>(new Answer(
                    usage.Get("rate_limits") is { } limits ? ParseWindows(limits, DateTimeOffset.Now, "Claude Code") : null, usage.Str("subscription_type"),
                    usage.Get("rate_limits_available")?.ValueKind == JsonValueKind.True));
            }, ct);
    }

    /// <summary>形如 <c>{"five_hour":{"utilization":18,"resets_at":"2026-…Z"},"seven_day":{…}}</c>，utilization 是 0–100。</summary>
    public static LimitReading? ParseWindows(JsonElement limits, DateTimeOffset at, string source)
    {
        var windows = new List<LimitWindow>();
        foreach (var (name, minutes) in new[] { ("five_hour", 300), ("seven_day", 10080) })
        {
            if (limits.Get(name) is not { } w || w.Num("utilization") is not { } used) continue;
            DateTimeOffset? reset = DateTimeOffset.TryParse(w.Str("resets_at"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var t) ? t : null;
            windows.Add(new LimitWindow(minutes, used, reset));
        }
        return windows.Count == 0 ? null : new LimitReading(windows, at, source);
    }

    /// <summary>Claude Code 每次查到额度都会记在自己的配置里。只取这一项，超过一天的不要。</summary>
    static LimitReading? Cached()
    {
        var folder = Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR") is { Length: > 0 } d ? d : Cli.Home;
        try { return ParseCache(File.ReadAllText(Path.Combine(folder, ".claude.json")), DateTimeOffset.Now); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    public static LimitReading? ParseCache(string json, DateTimeOffset now)
    {
        if (Json.Parse(json)?.Get("cachedUsageUtilization") is not { } c || c.Num("fetchedAtMs") is not { } ms || c.Get("utilization") is not { } limits) return null;
        var at = DateTimeOffset.FromUnixTimeMilliseconds((long)ms);
        return now - at > TimeSpan.FromDays(1) ? null : ParseWindows(limits, at, "Claude Code 上次的记录");
    }

    /// <summary>形如 <c>Current session: 23% used · resets Dec 27, 5:11am (Asia/Shanghai)</c>。</summary>
    public static LimitReading? Parse(string text, DateTimeOffset now)
    {
        var windows = new List<LimitWindow>();
        foreach (var (title, minutes) in new[] { ("Current session", 300), ("Current week (all models)", 10080) })
        {
            var line = text.Split('\n').FirstOrDefault(l => l.Contains(title));
            if (line is null || UsedPattern().Match(line) is not { Success: true } m) continue;
            var at = line.IndexOf("resets ", StringComparison.Ordinal);
            windows.Add(new LimitWindow(minutes, double.Parse(m.Value, CultureInfo.InvariantCulture), at < 0 ? null : ResetDate(line[(at + 7)..], now)));
        }
        return windows.Count == 0 ? null : new LimitReading(windows, now, "Claude Code");
    }

    public static DateTimeOffset? ResetDate(string raw, DateTimeOffset now)
    {
        var s = raw.Trim();
        var zone = TimeZoneInfo.Local;
        int open = s.LastIndexOf('('), close = s.LastIndexOf(')');
        if (open >= 0 && close > open)
        {
            if (TimeZoneInfo.TryFindSystemTimeZoneById(s[(open + 1)..close], out var z)) zone = z;
            s = s[..open].Trim();
        }
        s = s.Replace(" at ", ", ");
        var local = TimeZoneInfo.ConvertTime(now, zone).DateTime;
        // 没有年份或日期时，取现在之后最近的一次。
        foreach (var (format, yearly) in new[] { ("MMM d, h:mmtt", true), ("MMM d, htt", true), ("h:mmtt", false), ("htt", false) })
        {
            // 补上闰年再解析，否则 2 月 29 日在平年会解析失败。
            var (text, pattern) = yearly ? ("2028 " + s, "yyyy " + format) : (s, format);
            if (!DateTime.TryParseExact(text, pattern, CultureInfo.InvariantCulture, DateTimeStyles.None, out var d)) continue;
            for (var i = 0; i <= 4; i++)
            {
                DateTime t;
                if (!yearly) t = local.Date.AddDays(i) + d.TimeOfDay;
                else if (d.Day <= DateTime.DaysInMonth(local.Year + i, d.Month)) t = new DateTime(local.Year + i, d.Month, d.Day) + d.TimeOfDay;
                else continue;
                if (t >= local.AddMinutes(-1)) return new DateTimeOffset(t, zone.GetUtcOffset(t));
            }
        }
        return null;
    }

    [GeneratedRegex(@"[0-9.]+(?=% used)")]
    private static partial Regex UsedPattern();
}
