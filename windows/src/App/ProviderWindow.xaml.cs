using System.Diagnostics;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using TokenMonitor.Core;

namespace TokenMonitor;

/// <summary>填写或编辑一个服务商。要联网的，测试成功、看到数字后才能保存。</summary>
public partial class ProviderWindow : Window
{
    sealed record Field(string? Path, string Text) { public override string ToString() => Text; }

    static readonly string[] Currencies = ["CNY", "USD", "EUR", "HKD", "JPY", "GBP", "积分", "次", "Token"];
    static readonly (string Text, double Divisor)[] Units = [("不换算", 1), ("÷100（分）", 100), ("÷1000（厘）", 1000), ("÷10000", 10000), ("÷500000", 500000)];

    readonly ProviderStore store;
    readonly ProviderConfig? original;
    readonly CatalogItem info;
    readonly Guid id;
    readonly string untouched;
    readonly bool ready;
    /// <summary>最近一次测试成功时的连接内容。</summary>
    string? tested;
    string? lastHost;
    bool testing, lowEdited;

    public static void Add(ProviderStore store, CatalogItem item, string? name) => new ProviderWindow(store, item, null, name).ShowDialog();
    public static void Edit(ProviderStore store, ProviderConfig config) => new ProviderWindow(store, config.Info, config, null).ShowDialog();

    ProviderWindow(ProviderStore store, CatalogItem info, ProviderConfig? original, string? name)
    {
        InitializeComponent();
        (this.store, this.info, this.original, id) = (store, info, original, original?.Id ?? Guid.NewGuid());
        Title = original is null ? "添加服务商" : "编辑服务商";
        KindName.Text = info.Name;
        About.Text = info.About;
        Scroller.MaxHeight = SystemParameters.WorkArea.Height - 60;
        // 内容变多时窗口会变高，往上挪，保证底部的保存按钮看得到。
        SizeChanged += (_, _) => Dispatcher.BeginInvoke(() => Top = Math.Max(SystemParameters.WorkArea.Top, Math.Min(Top, SystemParameters.WorkArea.Bottom - ActualHeight)));
        CurrencyBox.ItemsSource = Currencies;
        UnitBox.ItemsSource = Units.Select(u => u.Text);
        ColorBox.ItemsSource = TokenMonitor.Icon.TintNames.Prepend("自动");

        var c = original ?? new ProviderConfig(id, info.Kind, name ?? info.DefaultName)
        {
            Currency = info.Unit, Site = info.Site, Brand = info.Kind == ProviderKind.Manual ? info.Icon : null,
            Custom = info.Kind == ProviderKind.NewApi ? new(Multiplier: 1 / 500000.0) : new(),
        };
        NameBox.Text = c.Name;
        ColorBox.SelectedIndex = c.Color + 1 ?? 0;
        RegionBox.SelectedIndex = (int)c.Region;
        CurrencyBox.Text = c.Currency;
        (UrlBox.Text, HeaderBox.Text, PrefixBox.Text) = (c.Custom.Url, c.Custom.Header, c.Custom.Prefix);
        var divisor = Math.Round(1 / c.Custom.Multiplier, 6);
        UnitBox.Text = Units.FirstOrDefault(u => u.Divisor == divisor).Text ?? Text(divisor);
        ShowFields([], c.Custom);
        lowEdited = original is not null;
        LowBox.Text = Text(original is null ? c.UsualLowLine : c.LowLine);
        FullBox.Text = Text(c.Manual?.Total ?? c.FullAmount);
        LeftBox.Text = Text(c.Manual?.Remaining);
        ExpiresBox.SelectedDate = c.Manual?.Expires?.LocalDateTime.Date;
        SiteBox.Text = c.Site;
        if (original is not null) KeyIdBox.Text = Secrets.Load(id)?.KeyId ?? "";

        static Visibility Show(bool b) => b ? Visibility.Visible : Visibility.Collapsed;
        var (custom, manual) = (info.Kind == ProviderKind.Custom, info.Kind == ProviderKind.Manual);
        ColorRow.Visibility = Show(info.Icon is null);
        RegionRow.Visibility = Show(info.HasRegions);
        UrlRow.Visibility = Show(c.HasUrl);
        UrlLabel.Text = custom ? "查询地址" : "站点地址";
        UrlBox.ToolTip = custom ? "例如 https://api.example.com/v1/balance" : "例如 https://api.example.com";
        CustomRows.Visibility = Show(custom);
        KeyIdRow.Visibility = Show(info.IdLabel is not null);
        KeyIdLabel.Text = info.IdLabel;
        KeyRows.Visibility = TestRow.Visibility = Show(!manual);
        KeyLabel.Text = custom ? "密钥（可不填）" : info.KeyLabel;
        CurrencyRow.Visibility = Show(info.UnitIsChosen);
        UnitRow.Visibility = Show(info.HasMultiplier);
        ManualRows.Visibility = Show(manual);
        SiteRow.Visibility = Show(custom || manual);
        LowRow.Visibility = Show(!c.IsPlan && !c.IsCosts);
        // 接口自己给总额，或者根本没有余额的，不用填总额。
        FullRow.Visibility = Show(!c.IsPlan && !c.IsCosts && info.Kind is not (ProviderKind.OpenRouter or ProviderKind.ElevenLabs or ProviderKind.NewApi or ProviderKind.LiteLlm or ProviderKind.StepPlan));

        lastHost = c.Host;
        untouched = Signature();
        ready = true;

        foreach (var box in new[] { RegionBox, ColorBox, RemainingBox, UsedBox, TotalBox }) box.SelectionChanged += (_, _) => Update();
        // 能输入的下拉框，选择和打字都会触发内部文本框的改动。
        foreach (var box in new[] { CurrencyBox, UnitBox }) box.AddHandler(TextBoxBase.TextChangedEvent, new TextChangedEventHandler((_, _) => Update()));
        foreach (var box in new[] { NameBox, UrlBox, HeaderBox, PrefixBox, KeyIdBox, LeftBox, SiteBox }) box.TextChanged += (_, _) => Update();
        KeyBox.PasswordChanged += (_, _) => Update();
        LowBox.TextChanged += (_, _) => { if (LowBox.IsKeyboardFocusWithin) lowEdited = true; };
        Update();
        Loaded += (_, _) => { if (manual && NameBox.Text == "") NameBox.Focus(); else if (manual) { LeftBox.Focus(); LeftBox.SelectAll(); } };
    }

    static string Text(double? v) => v?.ToString("0.####", CultureInfo.InvariantCulture) ?? "";

    double? Divisor() => Units.FirstOrDefault(u => u.Text == UnitBox.Text.Trim()) is { Text: not null } u ? u.Divisor
        : double.TryParse(UnitBox.Text.Trim().TrimStart('÷'), NumberStyles.Float | NumberStyles.AllowThousands, CultureInfo.InvariantCulture, out var v) && double.IsFinite(v) && v > 0 ? v : null;

    ProviderConfig Draft() => (original ?? new ProviderConfig(id, info.Kind, "")) with
    {
        Name = NameBox.Text.Trim(),
        Region = info.HasRegions ? (ProviderRegion)RegionBox.SelectedIndex : ProviderRegion.China,
        Currency = info.UnitIsChosen ? CurrencyBox.Text.Trim() : "CNY",
        Brand = original?.Brand ?? (info.Kind == ProviderKind.Manual ? info.Icon : null),
        Color = ColorBox.SelectedIndex > 0 ? ColorBox.SelectedIndex - 1 : null,
        Custom = !Has(UrlRow) ? new() : new(UrlBox.Text.Trim(), HeaderBox.Text.Trim(), PrefixBox.Text,
            Path(RemainingBox), Path(UsedBox), Path(TotalBox), 1 / (Divisor() ?? 1)),
    };
    static bool Has(FrameworkElement row) => row.Visibility == Visibility.Visible;
    static string? Path(ComboBox box) => (box.SelectedItem as Field)?.Path;

    /// <summary>决定「这个密钥能不能在这个地址查到余额」的全部内容。只在内存里比较。</summary>
    string Signature() => string.Join('\n', Draft().Connection, KeyIdBox.Text.Trim(), KeyBox.Password.Trim());

    /// <summary>已存的密钥只能继续发给原来的主机。</summary>
    bool CanReuseKey(ProviderConfig d) => original is not null && original.Host == d.Host;

    /// <summary>不用联网就能发现的问题。</summary>
    string? Mistake(ProviderConfig d) =>
        d.Name.Length == 0 ? "请填写名称"
        : info.UnitIsChosen && d.Currency.Length is 0 or > 12 ? "单位要填 1 到 12 个字"
        : info.HasMultiplier && Divisor() is null ? "单位换算要填大于 0 的数字"
        : Has(SiteRow) && SiteBox.Text.Trim() is { Length: > 0 } s && !(BalanceClient.CustomUrl(s) is { Scheme: "https" }) ? "官网要以 https:// 开头"
        : null;

    void Update()
    {
        if (!ready) return;
        var d = Draft();
        if (d.Host != lastHost)
        {
            lastHost = d.Host;
            if (d.Custom.RemainingPath is not null || d.Custom.UsedPath is not null || d.Custom.TotalPath is not null) { ShowFields([], new()); d = Draft(); }
        }
        Logo.Content = TokenMonitor.Icon.For(d);
        FieldRows.Visibility = info.Kind == ProviderKind.Custom && RemainingBox.Items.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        KeyNote.Text = (CanReuseKey(d) ? "已保存，不修改请留空。" : "") + $"密钥只存在这台电脑的 Windows 凭据管理器，只发给{(d.Host is { } h ? " " + h : "你填写的地址")}。 ";
        KeyLink.Inlines.Clear();
        if (KeyUrl(d) is not null) KeyLink.Inlines.Add("获取密钥");
        if (!lowEdited) LowBox.Text = Text(d.UsualLowLine);
        SiteButton.IsEnabled = BalanceClient.CustomUrl(SiteBox.Text) is { Scheme: "https" };

        var now = Signature();
        if (tested is not null && tested != now) { tested = null; Result.Text = "内容改过了，请重新测试"; }
        TestButton.IsEnabled = !testing;
        var mistake = Mistake(d);
        Problem.Text = d.Name.Length > 0 ? mistake : ""; // 刚打开还没填名称时不催
        SaveButton.IsEnabled = !testing && mistake is null
            && (info.Kind == ProviderKind.Manual ? LeftBox.Text.Trim().Length > 0 : tested == now || (original is not null && now == untouched));
        ToolTipService.SetShowOnDisabled(SaveButton, true);
        SaveButton.ToolTip = SaveButton.IsEnabled ? null : mistake ?? (info.Kind == ProviderKind.Manual ? "请填写当前剩余" : "测试成功后才能保存");
    }

    /// <summary>中国站和国际站的密钥页不同。</summary>
    string? KeyUrl(ProviderConfig d) => (d.Kind, d.Region) switch
    {
        (ProviderKind.Kimi, ProviderRegion.Global) => "https://platform.moonshot.ai/console/api-keys",
        (ProviderKind.StepFun, ProviderRegion.Global) => "https://platform.stepfun.ai/interface-key",
        (ProviderKind.MiniMax, ProviderRegion.Global) => "https://platform.minimax.io/console/admin-keys",
        (ProviderKind.GlmPlan, ProviderRegion.Global) => "https://z.ai/manage-apikey/apikey-list",
        (ProviderKind.TencentCloud, ProviderRegion.Global) => "https://console.tencentcloud.com/cam/capi",
        _ => info.KeyUrl,
    };

    static void Open(string url) => Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })?.Dispose();
    void OnKeyLink(object sender, RoutedEventArgs e) { if (KeyUrl(Draft()) is { } url) Open(url); }
    void OnSite(object sender, RoutedEventArgs e) { if (BalanceClient.CustomUrl(SiteBox.Text) is { Scheme: "https" } url) Open(url.AbsoluteUri); }

    /// <summary>列出返回里的数字；已选的路径即使还没测试也保留。</summary>
    void ShowFields(IReadOnlyList<NumericField> fields, CustomApi chosen)
    {
        foreach (var (box, path) in new[] { (RemainingBox, chosen.RemainingPath), (UsedBox, chosen.UsedPath), (TotalBox, chosen.TotalPath) })
        {
            var items = new List<Field> { new(null, "不使用") };
            items.AddRange(fields.Select(f => new Field(f.Path, $"{f.Path.Replace("~1", ".").Replace("~0", "~")}：{f.Value.ToString("#,0.######", CultureInfo.InvariantCulture)}")));
            if (fields.Count == 0 && path is not null) items.Add(new(path, path));
            box.ItemsSource = items;
            box.SelectedItem = items.Find(f => f.Path == path) ?? items[0];
        }
    }

    async void OnTest(object sender, RoutedEventArgs e)
    {
        var d = Draft();
        var started = Signature();
        (testing, tested) = (true, null);
        Result.Text = "正在测试…";
        Update();
        string text;
        IReadOnlyList<NumericField>? fields = null;
        var ok = false;
        try
        {
            var key = KeyBox.Password.Trim();
            var saved = key.Length == 0 && CanReuseKey(d) ? Secrets.Load(id) : null;
            var secret = new ProviderSecret(saved?.Key ?? key, info.IdLabel is null ? null : KeyIdBox.Text.Trim());
            if (d.Kind == ProviderKind.Custom) fields = await Task.Run(() => store.Client.FieldsAsync(d, secret));
            bool Gone(string? path) => path is not null && !fields!.Any(f => f.Path == path);
            if (fields is not null && ((d.Custom.RemainingPath ?? d.Custom.UsedPath) is null || Gone(d.Custom.RemainingPath) || Gone(d.Custom.UsedPath) || Gone(d.Custom.TotalPath)))
                text = $"连接成功，返回了 {fields.Count} 个数字。选好数字后再测试一次";
            else
            {
                var r = await Task.Run(() => store.Client.ReadAsync(d, secret, DateTimeOffset.Now));
                text = "成功：" + (r.Windows.Count > 0 ? string.Join("，", r.Windows.Select(w => $"{w.Label}剩 {Math.Floor(w.Remaining):0}%")) : new ProviderBalance(d, r, null, null).AmountText);
                ok = true;
            }
        }
        catch (BalanceException x) { text = x.Message; }
        catch (Exception x) { text = "测试失败：" + x.GetType().Name; }
        testing = false;
        if (Signature() != started) Result.Text = "内容改过了，请重新测试";
        else
        {
            if (fields is not null) ShowFields(fields, d.Custom);
            if (ok) tested = started;
            Result.Text = text;
        }
        Update();
    }

    void OnSave(object sender, RoutedEventArgs e)
    {
        var now = DateTimeOffset.Now;
        if (!Read(LowBox, out var low) || !Read(FullBox, out var full)) { Problem.Text = "提醒线和总额要填大于 0 的数字，或者留空"; return; }
        var d = Draft() with { LowLine = Has(LowRow) ? low : null, FullAmount = Has(FullRow) ? full : null, Site = SiteBox.Text.Trim() is { Length: > 0 } s ? s : null };
        if (d.Kind == ProviderKind.Manual)
        {
            if (!double.TryParse(LeftBox.Text.Trim(), NumberStyles.Float | NumberStyles.AllowThousands, CultureInfo.InvariantCulture, out var left) || !double.IsFinite(left)) { Problem.Text = "当前剩余要填数字"; return; }
            if (full < left) { Problem.Text = "总额不能小于剩余"; return; }
            DateTimeOffset? expires = ExpiresBox.SelectedDate is { } day ? new DateTimeOffset(day.Date) : null;
            d = d with { FullAmount = null, Manual = new(left, full, now, expires, expires is null ? null : expires == original?.Manual?.Expires ? original?.Manual?.Started : now) };
        }
        ProviderSecret? secret = null;
        if (d.Kind != ProviderKind.Manual && (Signature() != untouched || original is null))
        {
            var key = KeyBox.Password.Trim();
            var old = Secrets.Load(id);
            var next = new ProviderSecret(key.Length > 0 ? key : old is not null && CanReuseKey(d) ? old.Key : "", info.IdLabel is null ? null : KeyIdBox.Text.Trim());
            if (next != old) secret = next;
        }
        if (store.Save(d, secret)) Close();
        else Problem.Text = "没能写入 Windows 凭据管理器，没有保存";
    }

    static bool Read(TextBox box, out double? value)
    {
        value = null;
        if (box.Text.Trim() is not { Length: > 0 } s) return true;
        if (!double.TryParse(s, NumberStyles.Float | NumberStyles.AllowThousands, CultureInfo.InvariantCulture, out var v) || !double.IsFinite(v) || v <= 0) return false;
        value = v;
        return true;
    }
}
