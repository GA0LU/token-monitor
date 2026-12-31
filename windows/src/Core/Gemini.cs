using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace TokenMonitor.Core;

public enum GeminiMode { Off, Cli, File }

/// <summary>
/// Antigravity 里的 Gemini 额度。Cli：定时运行官方的 agy usage --json；File：只读用户自己运行后保存的文件。
/// 不碰 Antigravity 的登录令牌，也不用 agy -p /usage，旧版可能把它当提示词发给模型。
/// </summary>
public sealed partial class GeminiProvider(Func<GeminiMode> mode, string file) : ILimitProvider
{
    public static string? FindBinary() => Cli.Find("agy", Path.Combine(Cli.LocalAppData, "agy", "bin", "agy.exe"));

    public async Task<LimitReading> ReadAsync(CancellationToken ct)
    {
        switch (mode())
        {
            case GeminiMode.Off:
                throw new LimitException("未开启", NextStep.Enable);
            case GeminiMode.File:
                if (!File.Exists(file)) throw new LimitException("还没有保存过额度文件", NextStep.CopyCommand);
                var text = await File.ReadAllTextAsync(file, ct); // PowerShell 5 会存成 UTF-16，这里按 BOM 识别
                return Parse(text, File.GetLastWriteTime(file), "手动保存的文件")
                    ?? throw new LimitException("额度文件里没有 Gemini 额度", NextStep.CopyCommand);
            default:
                var binary = FindBinary() ?? throw new LimitException("没有找到 Antigravity", NextStep.Install);
                var r = await Cli.RunAsync(binary, ["usage", "--json"], TimeSpan.FromSeconds(60), ct);
                if (Parse(r.Output, DateTimeOffset.Now, "Antigravity") is { } reading) return reading;
                var version = "";
                try { version = (await Cli.RunAsync(binary, ["--version"], TimeSpan.FromSeconds(15), ct)).Output.Trim(); } catch (LimitException) { }
                throw Failure(r, version);
        }
    }

    public static LimitException Failure(Cli.Result r, string version)
    {
        var o = Json.Parse(r.Output);
        var detail = $"agy {version}，退出码 {r.ExitCode}，{Summary(o) ?? (r.Output.Trim() == "" ? "没有输出" : r.Output)} {r.Error}";
        var error = (r.Error + o?.Str("error")).ToLowerInvariant();
        if (error.Contains("sign in") || error.Contains("authentication required") || error.Contains("not logged in") || error.Contains("agy login"))
            return new("需要登录 Antigravity", NextStep.SignIn, detail);
        // usage 子命令从 1.5.22 开始有。
        if (VersionPattern().Match(version) is { Success: true } m && Version.Parse(m.Value) < new Version(1, 5, 22))
            return new("Antigravity 工具版本太旧", NextStep.Update, detail);
        return o?.Str("status") == "SUCCESS" ? new("这个账号没有返回额度", detail: detail)
            : new("查询失败，请检查网络", detail: detail);
    }

    /// <summary>成功但认不出额度时，只列出有哪些组和额度，方便对照。</summary>
    static string? Summary(JsonElement? o) => o is not { } x ? null
        : $"status={x.Str("status")} error={x.Str("error")} " + string.Join("；", (x.Get("command")?.Get("data")?.Items("groups") ?? [])
            .Select(g => $"{g.Str("name")}: {string.Join(", ", g.Items("buckets").Select(b => $"{b.Str("id")}/{b.Str("window")}={b.Num("remaining_fraction")}"))}"));

    /// <summary>只取 Gemini 那一组，同一份返回里还有 Claude 和 GPT 一组。</summary>
    public static LimitReading? Parse(string text, DateTimeOffset at, string source)
    {
        if (Json.Parse(text)?.Get("command") is not { } command || command.Str("name") != "usage" || command.Get("data") is not { } data) return null;
        var windows = new List<LimitWindow>();
        foreach (var b in data.Items("groups").Where(IsGemini).SelectMany(g => g.Items("buckets")))
        {
            var kind = $"{b.Str("id")} {b.Str("window")}".ToLowerInvariant();
            var minutes = kind.Contains("5h") ? 300 : kind.Contains("weekly") ? 10080 : 0;
            if (minutes == 0 || windows.Any(w => w.Minutes == minutes) || b.Get("disabled")?.ValueKind == JsonValueKind.True) continue;
            if (b.Num("remaining_fraction") is not { } left || left is < 0 or > 1) continue;
            // 还没开始用的窗口，重置时间是 1970 年，等于没有。
            DateTimeOffset? reset = DateTimeOffset.TryParse(b.Str("reset_time"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var t)
                && t > DateTimeOffset.UnixEpoch ? t : null;
            windows.Add(new LimitWindow(minutes, (1 - left) * 100, reset));
        }
        return windows.Count == 0 ? null : new LimitReading([.. windows.OrderBy(w => w.Minutes)], at, source);
    }

    static bool IsGemini(JsonElement group) => group.Str("name")?.Contains("gemini", StringComparison.OrdinalIgnoreCase) == true
        || group.Items("buckets").Any(b => b.Str("id")?.StartsWith("gemini") == true);

    [GeneratedRegex(@"\d+\.\d+\.\d+")] private static partial Regex VersionPattern();
}
