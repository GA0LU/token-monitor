using System.ComponentModel;
using System.Text;
using System.Windows;
using System.Windows.Media;
using TokenMonitor.Core;

namespace TokenMonitor;

/// <summary>重置倒计时条的一格。</summary>
public sealed record Segment(GridLength Filled, GridLength Empty)
{
    public override string ToString() => ""; // 读屏软件不必念每一格
}

/// <summary>这家没有这一栏的限制，例如 Grok 没有 5 小时限制。</summary>
public sealed record NoLimit
{
    public override string ToString() => "无此限制";
}

/// <param name="Segments">离重置还剩的时间；没有重置时间或已重置时为空，不画条。</param>
/// <param name="NumberBrush">额度不多时数字也变色，平时为空，用文字颜色。</param>
public sealed record Row(string Number, string Unit, Brush? NumberBrush, GridLength Filled, GridLength Empty, Brush Brush, string Reset, string Detail, IReadOnlyList<Segment> Segments)
{
    public override string ToString() => $"{Number}{Unit} {Detail}";
}

/// <summary>悬浮窗里的一家。</summary>
public sealed class Card(Vendor vendor) : INotifyPropertyChanged
{
    public Vendor Vendor { get; } = vendor;
    public LimitReading? Reading { get; private set; }
    public LimitException? Error { get; private set; }
    public bool IsBusy { get; private set; }

    /// <summary>左栏放一天以内的窗口，右栏放更长的。</summary>
    public object? Short { get; private set; }
    public object? Long { get; private set; }
    /// <summary>没有数字时提示占数字的位置，有数字时放在下面一行。</summary>
    public int MessageRow { get; private set; }
    public string? MessageDetail { get; private set; }
    public string? Message { get; private set; }
    public string? ActionText { get; private set; }

    public event PropertyChangedEventHandler? PropertyChanged;

    int running;
    DateTimeOffset pausedUntil;
    public override string ToString() => $"{Vendor.Name} {Message}"; // 读屏软件念的内容

    /// <param name="automatic">定时刷新。被限流时跳过，用户自己点的不跳过。</param>
    public async Task RefreshAsync(bool automatic = false)
    {
        if (automatic && DateTimeOffset.Now < pausedUntil) return;
        if (Interlocked.Exchange(ref running, 1) == 1) return;
        IsBusy = true;
        Render();
        try
        {
            Reading = await Task.Run(() => Vendor.Provider.ReadAsync(CancellationToken.None));
            Error = null;
        }
        catch (LimitException e)
        {
            Error = e;
            if (e.Pause is { } pause) pausedUntil = DateTimeOffset.Now + pause;
            // 关闭、未安装或未登录时，旧数字可能属于另一个来源或账号，不再显示。
            if (e.Next != NextStep.Retry && e.Pause is null) Reading = null;
        }
        catch (Exception e) { Error = new LimitException("读取失败：" + e.Message); }
        IsBusy = false;
        running = 0;
        Render();
    }

    /// <summary>数字没变时也要定期调用：倒计时和「已重置」取决于当前时间。</summary>
    public void Render()
    {
        var now = DateTimeOffset.Now;
        Row? Find(bool isShort) => Reading?.Windows.FirstOrDefault(w => w.Minutes < 1440 == isShort) is { } w ? ToRow(w, now) : null;
        (Short, Long) = (Find(true), Find(false));
        if (Reading is not null) Short ??= new NoLimit();
        MessageRow = Reading is null ? 0 : 1;
        Message = Error is { } e ? Reading is { } old ? $"更新失败，这是 {Clock(old.ObservedAt, now)} 的数据" : e.Message
            : Reading is null ? "正在读取…"
            : now - Reading.ObservedAt > TimeSpan.FromMinutes(20) ? $"这是 {Clock(Reading.ObservedAt, now)} 的数据"
            : null;
        ActionText = IsBusy ? null : Error?.Next switch
        {
            NextStep.Install => "安装", NextStep.Update => "更新", NextStep.SignIn => "登录", NextStep.Enable => "开启",
            NextStep.CopyCommand => "怎么保存", NextStep.Retry => "重试", _ => null,
        };
        MessageDetail = Error?.Message ?? Message;
        PropertyChanged?.Invoke(this, new(null)); // 全部重新读取
    }

    internal static Row ToRow(LimitWindow w, DateTimeOffset now)
    {
        // 栏目标题是 5 小时和 7 天，别的长度要另外写明。
        var other = w.Minutes is 300 or 10080 ? "" : w.Label + " · ";
        if (w.IsExpired(now))
            return new Row("—", "", Brushes.Gray, new(0, GridUnitType.Star), new(1, GridUnitType.Star), Brushes.Gray, "等待数据", "额度已重置，等待新数据", []);
        // 向下取整：剩 0.4% 不写成 1%，剩 99.9% 不写成 100%。
        var left = Math.Floor(w.Remaining + 1e-9);
        var brush = w.Remaining < 10 ? Red : w.Remaining < 30 ? Orange : Green;
        return new Row($"{left:0}", "%", brush == Green ? null : brush, new(w.Remaining, GridUnitType.Star), new(100 - w.Remaining, GridUnitType.Star), brush,
            other + (w.ResetsAt is { } r ? Countdown(r - now) + "后重置" : w.Remaining >= 100 ? "未开始" : ""),
            w.ResetsAt is { } at ? $"剩 {left:0}%。{at.ToLocalTime():M月d日 HH:mm} 重置，还有 {Countdown(at - now)}。\n细条是离重置还剩的时间，额度条比它短，说明用得偏快。"
                : w.Remaining >= 100 ? "尚未开始计时" : "重置时间未知",
            w.TimeFraction(now) is null ? [] : [.. Enumerable.Range(0, w.TimeSegments).Select(i => w.SegmentFill(i, now))
                .Select(f => new Segment(new(f, GridUnitType.Star), new(1 - f, GridUnitType.Star)))]);
    }

    public static readonly Brush Green = Solid(0x2F, 0xBF, 0x71), Orange = Solid(0xF5, 0x9E, 0x0B), Red = Solid(0xF0, 0x52, 0x4B);
    static SolidColorBrush Solid(byte r, byte g, byte b) { var x = new SolidColorBrush(Color.FromRgb(r, g, b)); x.Freeze(); return x; }

    internal static string Countdown(TimeSpan left)
    {
        var t = TimeSpan.FromMinutes(Math.Ceiling(left.TotalMinutes)); // 不足一分钟算一分钟
        return t.TotalDays >= 1 ? $"{(int)t.TotalDays}天" + (t.Hours > 0 ? $"{t.Hours}小时" : "") : t.TotalHours >= 1 ? $"{(int)t.TotalHours}小时" + (t.Minutes > 0 ? $"{t.Minutes}分" : "") : $"{t.Minutes}分钟";
    }

    public static string Clock(DateTimeOffset t, DateTimeOffset now) =>
        t.ToLocalTime().ToString(t.ToLocalTime().Date == now.ToLocalTime().Date ? "HH:mm" : "M月d日 HH:mm");
}

public static class Diagnostics
{
    /// <summary>给用户复制的状态，不含令牌、账号，路径里的用户目录也会替换掉。</summary>
    public static string Text(IEnumerable<Card> cards, IEnumerable<ProviderCard> providers)
    {
        var s = new StringBuilder($"Token Monitor {typeof(App).Assembly.GetName().Version?.ToString(3)}，{Environment.OSVersion.VersionString}\r\n");
        foreach (var c in cards)
        {
            var tool = c.Vendor.FindTool();
            s.Append($"{c.Vendor.Name}：{(tool is null ? "没有找到命令行工具" : tool)}；");
            s.Append(c.Reading is { } r ? string.Join("，", r.Windows.Select(w => $"{w.Label}剩 {w.Remaining:0.#}%")) + $"（{r.Source}）" : "没有数据");
            s.Append(c.Error is { } e ? $"；{e.Message}{(e.Detail is { } d ? $"［{d}］" : "")}\r\n" : "\r\n");
        }
        // 自定义服务商只写类型和结果，不写名称、地址、余额。
        foreach (var p in providers)
            s.Append($"自定义服务商 {p.Config.Kind}：{(p.Reading is null ? "没有数据" : "有数据")}{(p.Error is { } e ? "；" + e.Message : "")}\r\n");
        return s.ToString().Replace(Cli.Home, "%USERPROFILE%", StringComparison.OrdinalIgnoreCase);
    }
}
