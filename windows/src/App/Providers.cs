using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Media;
using TokenMonitor.Core;

namespace TokenMonitor;

/// <summary>密钥存在 Windows 凭据管理器，由系统按当前用户加密。</summary>
static class Secrets
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Credential
    {
        public int Flags, Type;
        public string TargetName;
        public string? Comment;
        public long LastWritten;
        public int BlobSize;
        public nint Blob;
        public int Persist, AttributeCount;
        public nint Attributes;
        public string? TargetAlias;
        public string? UserName;
    }
    [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredWrite(ref Credential c, int flags);
    [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredRead(string target, int type, int flags, out nint c);
    [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredDelete(string target, int type, int flags);
    [DllImport("advapi32.dll")] static extern void CredFree(nint c);

    const int Generic = 1, LocalMachine = 2; // 只留在这台电脑，不随账号漫游
    static string Target(Guid id) => "TokenMonitor/" + id;

    public static bool Save(Guid id, ProviderSecret secret)
    {
        var data = JsonSerializer.SerializeToUtf8Bytes(secret);
        var blob = Marshal.AllocHGlobal(data.Length);
        try
        {
            Marshal.Copy(data, 0, blob, data.Length);
            var c = new Credential { Type = Generic, TargetName = Target(id), BlobSize = data.Length, Blob = blob, Persist = LocalMachine, UserName = "Token Monitor" };
            return CredWrite(ref c, 0);
        }
        finally { Marshal.FreeHGlobal(blob); }
    }

    public static ProviderSecret? Load(Guid id)
    {
        if (!CredRead(Target(id), Generic, 0, out var p)) return null;
        try
        {
            var c = Marshal.PtrToStructure<Credential>(p);
            var data = new byte[c.BlobSize];
            Marshal.Copy(c.Blob, data, 0, data.Length);
            return JsonSerializer.Deserialize<ProviderSecret>(data);
        }
        catch (JsonException) { return null; }
        finally { CredFree(p); }
    }

    public static void Delete(Guid id) => CredDelete(Target(id), Generic, 0);
}

/// <summary>悬浮窗里的一个自定义服务商。</summary>
public sealed class ProviderCard(ProviderConfig config) : INotifyPropertyChanged
{
    public ProviderConfig Config { get; set; } = config;
    public BalanceReading? Reading { get; set; }
    public BalanceException? Error { get; set; }
    public SpendEstimate? Estimate { get; set; }
    public bool IsBusy { get; set; }
    /// <summary>设置改过就加一，改之前发出的查询结果作废。</summary>
    public int Version { get; set; }

    public override string ToString() => $"{Config.Name} {AmountLabel}{Amount} {LevelText} {Footer}";
    public Icon Icon => Icon.For(Config);
    public string AmountLabel { get; private set; } = "";
    public string Amount { get; private set; } = "";
    public string? LevelText { get; private set; }
    public Brush LevelBrush { get; private set; } = Card.Green;
    public Segment? Bar { get; private set; }
    public Visibility BarVisibility => Bar is null ? Visibility.Collapsed : Visibility.Visible;
    public string Footer { get; private set; } = "";
    public string? Detail { get; private set; }
    public string? ActionText { get; private set; }
    /// <summary>套餐按 5 小时和 7 天两栏显示，其余显示金额。</summary>
    public object? Short { get; private set; }
    public object? Long { get; private set; }
    public Visibility PlanVisibility => Reading?.Windows.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    public Visibility BalanceVisibility => Reading?.Windows.Count > 0 ? Visibility.Collapsed : Visibility.Visible;
    /// <summary>手动记录的到期倒计时，或接口给出的重置日期。</summary>
    public Segment? Countdown { get; private set; }
    public Visibility CountdownVisibility => Countdown is null ? Visibility.Collapsed : Visibility.Visible;

    public event PropertyChangedEventHandler? PropertyChanged;

    public void Render()
    {
        var now = DateTimeOffset.Now;
        var b = new ProviderBalance(Config, Reading, Error, Estimate);
        // 「剩 ¥86.20」拆成小字和大字
        var amount = b.AmountText?.Split(' ', 2) ?? [];
        (AmountLabel, Amount) = amount.Length == 2 ? (amount[0] + " ", amount[1]) : ("", b.AmountText ?? "");
        (LevelText, LevelBrush) = b.Level switch
        {
            BalanceLevel.Empty => ("余额不足", Card.Red), BalanceLevel.Low => ("余额偏低", Card.Orange), _ => ((string?)null, Card.Green),
        };
        Row? Find(bool isShort) => Reading?.Windows.FirstOrDefault(w => w.Minutes < 1440 == isShort) is { } w ? Card.ToRow(w, now) : null;
        (Short, Long) = (Find(true) as object ?? new NoLimit(), Find(false) as object ?? new NoLimit());
        Bar = b.Fraction is { } f ? new(new(f, GridUnitType.Star), new(1 - f, GridUnitType.Star)) : null;
        var parts = new List<string>();
        if (Error is { } e) parts.Add(Reading is { } old ? $"更新失败，这是 {Card.Clock(old.ObservedAt, now)} 的数据" : e.Message);
        else if (Reading is null) parts.Add("正在查询…");
        else if (Config.Manual is { } manual)
        {
            var days = (now.LocalDateTime.Date - manual.UpdatedAt.LocalDateTime.Date).Days;
            parts.Add(manual.IsExpired(now) ? "已到期，请更新" : days > 7 ? $"{days} 天前填写，可能已过时" : days > 0 ? $"{days} 天前填写" : "今天填写");
        }
        else
        {
            if (Reading?.Amounts.Count > 1) parts.Add("另有 " + string.Join("、", Reading.Amounts.Skip(1).Select(m => Money.Format(m.Remaining ?? 0, m.Currency))));
            if (b.SpendText(now) is { } spend) parts.Add(spend);
            if (Reading?.Main is { Remaining: not null, Used: { } used } && Reading.Spend.Count == 0) parts.Add($"{Reading.UsedLabel} {Money.Format(used, Reading.Main.Currency)}");
        }
        if (Reading?.ResetsAt is { } reset && reset > now) parts.Add($"{reset.LocalDateTime:M月d日}{(Config.Manual is null ? "重置" : "到期")}");
        Countdown = Config.Manual?.TimeFraction(now) is { } t ? new(new(t, GridUnitType.Star), new(1 - t, GridUnitType.Star)) : null;
        Footer = string.Join(" · ", parts);
        Detail = string.Join("\n", new[]
        {
            Error?.Message, b.SpendText(now), b.WeekText(now),
            Reading is null || Config.Manual is not null || Reading.Windows.Count > 0 ? null : Reading.Spend.Count > 0 ? "花费由服务商提供" : Estimate is null ? null : "花费按余额下降估算，充值不计入",
            Reading is null ? null : "更新于 " + Card.Clock(Reading.ObservedAt, now),
        }.OfType<string>());
        ActionText = Config.Manual is not null ? "更新" : IsBusy || Error is null ? null : Error.NeedsKey ? "换密钥" : "重试";
        PropertyChanged?.Invoke(this, new(null)); // 全部重新读取
    }
}

/// <summary>自定义服务商的设置、密钥、余额和花费记录。</summary>
public sealed class ProviderStore
{
    static readonly string LedgerPath = Path.Combine(Settings.Folder, "spend.json");
    readonly Settings settings;
    readonly bool demo;
    readonly SpendLedger ledger = new();

    public BalanceClient Client { get; } = new();
    public List<ProviderCard> Cards { get; private set; } = [];
    public IEnumerable<ProviderCard> Visible => Cards.Where(c => demo || !settings.Hidden.Contains(c.Config.Id.ToString()));
    /// <summary>增删、排序、改名或显示隐藏之后。</summary>
    public event Action? Changed;

    public ProviderStore(Settings settings) : this(settings, false)
    {
        Cards = [.. settings.Providers.Select(p => new ProviderCard(p))];
        try { ledger = JsonSerializer.Deserialize<SpendLedger>(File.ReadAllText(LedgerPath)) ?? new(); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { }
        foreach (var c in Cards) c.Render();
    }

    ProviderStore(Settings settings, bool demo) => (this.settings, this.demo) = (settings, demo);

    void SaveLedger() => Settings.WriteFile(LedgerPath, JsonSerializer.Serialize(ledger));

    void SaveSettings()
    {
        if (demo) return;
        settings.Providers = [.. Cards.Select(c => c.Config)];
        settings.Save();
    }

    public void RefreshAll()
    {
        foreach (var c in Visible) _ = RefreshAsync(c);
    }

    public async Task RefreshAsync(ProviderCard card)
    {
        if (demo || card.IsBusy) return;
        var (version, config) = (card.Version, card.Config);
        card.IsBusy = true;
        card.Render();
        BalanceReading? reading = null;
        BalanceException? error = null;
        try
        {
            var secret = Secrets.Load(config.Id) ?? (config.Kind is ProviderKind.Custom or ProviderKind.Manual ? new ProviderSecret("") : null) ?? throw new BalanceException("还没有填写密钥", true);
            reading = await Task.Run(() => Client.ReadAsync(config, secret, DateTimeOffset.Now));
        }
        catch (BalanceException e) { error = e; }
        catch (Exception e) { error = new BalanceException("读取失败：" + e.GetType().Name); }
        if (card.Version != version || !Cards.Contains(card)) return; // 查询期间改过设置或已删除
        card.IsBusy = false;
        card.Error = error;
        if (reading is not null)
        {
            card.Reading = reading;
            if (config.Kind != ProviderKind.Manual) // 手动改的数字不是花费
            {
                ledger.Record(config.Id, reading.Main, reading.ObservedAt);
                SaveLedger();
            }
        }
        card.Estimate = ledger.Estimate(config.Id, DateTimeOffset.Now);
        card.Render();
    }

    /// <param name="secret">为 null 时沿用已存的密钥。</param>
    public bool Save(ProviderConfig config, ProviderSecret? secret)
    {
        if (!demo && secret is not null && !Secrets.Save(config.Id, secret)) return false;
        var card = Cards.Find(c => c.Config.Id == config.Id);
        if (card is null) Cards.Add(card = new ProviderCard(config));
        else if (secret is not null || card.Config.Connection != config.Connection)
        {
            // 可能换了账号，旧余额和花费记录都不能接着用。
            (card.Reading, card.Estimate) = (null, null);
            ledger.Entries.Remove(config.Id);
            if (!demo) SaveLedger();
        }
        card.Config = config;
        card.Error = null;
        card.IsBusy = false;
        card.Version++;
        card.Render();
        SaveSettings();
        Changed?.Invoke();
        _ = RefreshAsync(card);
        return true;
    }

    public void Delete(ProviderCard card)
    {
        Cards.Remove(card);
        if (!demo)
        {
            Secrets.Delete(card.Config.Id);
            ledger.Entries.Remove(card.Config.Id);
            SaveLedger();
            settings.Hidden.Remove(card.Config.Id.ToString());
        }
        SaveSettings();
        Changed?.Invoke();
    }

    public void MoveUp(ProviderCard card)
    {
        var i = Cards.IndexOf(card);
        if (i <= 0) return;
        (Cards[i - 1], Cards[i]) = (Cards[i], Cards[i - 1]);
        SaveSettings();
        Changed?.Invoke();
    }

    public bool IsShown(ProviderCard card) => !settings.Hidden.Contains(card.Config.Id.ToString());

    public void Show(ProviderCard card, bool shown)
    {
        if (shown) settings.Hidden.Remove(card.Config.Id.ToString()); else settings.Hidden.Add(card.Config.Id.ToString());
        SaveSettings();
        Changed?.Invoke();
        if (shown) _ = RefreshAsync(card);
    }

    /// <summary>示例数字，不联网，也不碰已保存的服务商。</summary>
    public static ProviderStore Demo(Settings settings)
    {
        var now = DateTimeOffset.Now;
        ProviderCard Fake(ProviderKind kind, string name, Money money, SpendEstimate? estimate = null, Spend[]? spend = null, BalanceException? error = null, ProviderConfig? config = null, LimitWindow[]? windows = null)
        {
            var c = new ProviderCard((config ?? new(Guid.NewGuid(), kind, name)) with { LowLine = 10 }) { Reading = error is null ? new([money], now) { Spend = spend ?? [], Windows = windows ?? [], ResetsAt = config?.Manual?.Expires } : null, Estimate = estimate, Error = error };
            c.Render();
            return c;
        }
        return new(settings, true)
        {
            Cards =
            [
                Fake(ProviderKind.DeepSeek, "DeepSeek", new("CNY", 86.2), new(now.AddDays(-9), 3.42, 21.7)),
                Fake(ProviderKind.Aliyun, "阿里云（通义千问）", new("CNY", 6.35), new(now.AddDays(-2), 0.8, 2.1)),
                Fake(ProviderKind.OpenRouter, "OpenRouter", new("USD", 74.5, 25.5, 100), spend: [new("今天花费", 1.5)]),
                Fake(ProviderKind.GlmPlan, "GLM", new(""), windows: [new(300, 35, now.AddHours(2.4)), new(10080, 52, now.AddDays(4.2))]),
                Fake(ProviderKind.Manual, "Groq", new("USD", 18.5, null, 25), config: new(Guid.NewGuid(), ProviderKind.Manual, "Groq")
                    { Brand = "groq", Currency = "USD", Manual = new(18.5, 25, now.AddDays(-3), now.AddDays(12), now.AddDays(-18)) }),
                Fake(ProviderKind.Kimi, "Kimi", new("CNY"), error: new("密钥无效或已过期", true)),
            ],
        };
    }
}
