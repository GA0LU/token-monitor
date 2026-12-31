namespace TokenMonitor.Core;

/// <summary>一个额度窗口，例如 5 小时或 7 天。数据层存已用，界面一律显示剩余。</summary>
public sealed record LimitWindow(int Minutes, double UsedPercent, DateTimeOffset? ResetsAt)
{
    public double Remaining => Math.Clamp(100 - UsedPercent, 0, 100);

    public string Label => Minutes switch
    {
        <= 0 => "额度",
        _ when Minutes % 1440 == 0 => $"{Minutes / 1440} 天",
        _ when Minutes % 60 == 0 => $"{Minutes / 60} 小时",
        _ => $"{Minutes} 分钟",
    };

    /// <summary>窗口已重置：旧百分比不再有效，也不能当成剩余 100%。</summary>
    public bool IsExpired(DateTimeOffset now) => ResetsAt is { } r && r <= now;

    /// <summary>离重置的时间占整个窗口的比例，越接近重置越小。没有重置时间或已经重置时为 null，不画条。</summary>
    public double? TimeFraction(DateTimeOffset now) =>
        Minutes > 0 && ResetsAt is { } r && r > now ? Math.Min((r - now).TotalMinutes / Minutes, 1) : null;

    /// <summary>时间条分几格：5 小时分 5 格，7 天分 7 格，其他长度不分格。</summary>
    public int TimeSegments =>
        Minutes % 1440 == 0 && Minutes / 1440 is >= 2 and <= 7 ? Minutes / 1440 : Minutes % 60 == 0 && Minutes / 60 is >= 2 and <= 7 ? Minutes / 60 : 1;

    /// <summary>第 index 格填多满，剩余时间靠左。</summary>
    public double SegmentFill(int index, DateTimeOffset now) => Math.Clamp((TimeFraction(now) ?? 0) * TimeSegments - index, 0, 1);
}

public sealed record LimitReading(IReadOnlyList<LimitWindow> Windows, DateTimeOffset ObservedAt, string Source);

/// <summary>读不到额度时，用户能做的下一步。界面据此放按钮。</summary>
public enum NextStep { Retry, Install, Update, SignIn, Enable, CopyCommand }

/// <param name="detail">官方工具返回的原文片段，只出现在诊断信息里，交出前会去掉邮箱和像令牌的长串。</param>
public sealed partial class LimitException(string message, NextStep next = NextStep.Retry, string? detail = null) : Exception(message)
{
    public NextStep Next { get; } = next;
    /// <summary>服务器可能在限流：这段时间内不自动重试，也不丢掉上次的数字。用户点按钮不受限制。</summary>
    public TimeSpan? Pause { get; init; }
    public string? Detail { get; } = string.IsNullOrWhiteSpace(detail) ? null : Redact(detail);

    public static string Redact(string text)
    {
        var s = LongToken().Replace(Email().Replace(text, "<邮箱>"), "<略>").ReplaceLineEndings(" ").Trim();
        return s.Length > 400 ? s[..400] + "…" : s;
    }

    [System.Text.RegularExpressions.GeneratedRegex(@"[^\s@""'<>:=]+@[^\s@""'<>]+")]
    private static partial System.Text.RegularExpressions.Regex Email();
    [System.Text.RegularExpressions.GeneratedRegex(@"[A-Za-z0-9_\-\.~+/=]{24,}")]
    private static partial System.Text.RegularExpressions.Regex LongToken();
}

public interface ILimitProvider
{
    Task<LimitReading> ReadAsync(CancellationToken ct);
}
