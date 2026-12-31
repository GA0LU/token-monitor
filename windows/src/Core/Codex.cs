using System.Text.Json;

namespace TokenMonitor.Core;

/// <summary>通过 Codex 自带的 app-server 查询额度。登录由 Codex 自己处理，不读取它的令牌。</summary>
public sealed class CodexProvider : ILimitProvider
{
    public static string? FindBinary() => Cli.Find("codex", Path.Combine(Cli.LocalAppData, "Programs", "OpenAI", "Codex", "bin", "codex.exe"));

    public async Task<LimitReading> ReadAsync(CancellationToken ct)
    {
        var binary = FindBinary() ?? throw new LimitException("没有找到 Codex", NextStep.Install);
        return await Cli.TalkAsync<LimitReading>(Cli.StartInfo(binary, "app-server"), "Codex",
            """{"id":1,"method":"initialize","params":{"clientInfo":{"name":"token_monitor","title":"Token Monitor","version":"0.2.0"}}}""",
            TimeSpan.FromSeconds(25), async (o, send) =>
            {
                if (o.Get("method") is not null || o.Num("id") is not { } id) return null;
                if (o.Get("error") is { } error) throw Failure(error.Str("message") ?? "未知错误");
                if (id == 1)
                {
                    await send("""{"method":"initialized"}""");
                    await send("""{"id":2,"method":"account/rateLimits/read"}""");
                    return null;
                }
                return (o.Get("result") is { } r ? Parse(r, DateTimeOffset.Now) : null) ?? throw new LimitException("Codex 返回的额度格式无法识别");
            }, ct);
    }

    /// <summary>未登录时返回的原文没有见过实例，按关键词判断。</summary>
    public static LimitException Failure(string message)
    {
        var m = message.ToLowerInvariant();
        var signedOut = m.Contains("auth") || m.Contains("login") || m.Contains("log in") || m.Contains("sign in");
        return signedOut ? new LimitException("需要用 ChatGPT 账号登录 Codex", NextStep.SignIn) : new LimitException("Codex：" + message);
    }

    public static LimitReading? Parse(JsonElement result, DateTimeOffset now)
    {
        if ((result.Get("rateLimitsByLimitId")?.Get("codex") ?? result.Get("rateLimits")) is not { } s) return null;
        var windows = new List<LimitWindow>();
        foreach (var name in new[] { "primary", "secondary" })
        {
            if (s.Get(name) is not { } w || w.Num("usedPercent") is not { } used) continue;
            windows.Add(new LimitWindow((int)(w.Num("windowDurationMins") ?? 0), used,
                w.Num("resetsAt") is { } t ? DateTimeOffset.FromUnixTimeSeconds((long)t) : null));
        }
        return windows.Count == 0 ? null : new LimitReading(windows, now, "Codex");
    }
}
