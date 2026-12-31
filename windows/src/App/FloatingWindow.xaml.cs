using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;
using TokenMonitor.Core;

namespace TokenMonitor;

public partial class FloatingWindow : Window
{
    readonly Settings settings;
    readonly Card[] cards;
    readonly ProviderStore providers;
    readonly FileSystemWatcher geminiWatcher;
    SettingsWindow? settingsWindow;
    /// <summary>拖动时鼠标按住的位置。不用 DragMove，因为窗口设成了点击不激活。</summary>
    Point? grab;

    public FloatingWindow(Settings settings, Card[] cards, ProviderStore providers, bool demo)
    {
        InitializeComponent();
        this.settings = settings;
        this.cards = cards;
        this.providers = providers;
        providers.Changed += ShowProviders;
        ShowProviders();
        if (demo) Heading.Text = "剩余额度（示例数字）";
        ApplySettings();

        DpiChanged += (_, _) => ApplyScale();
        SourceInitialized += (_, _) => { ApplyScale(); ApplyWindowStyles(); PlaceOnScreen(); ApplyScale(); };
        // 等这次改尺寸做完再动位置；底板重画一次，免得新长出来的部分空着。
        SizeChanged += (_, _) => Dispatcher.BeginInvoke(() => { KeepOnScreen(); Panel.InvalidateVisual(); }, DispatcherPriority.Background);
        MouseLeftButtonDown += (_, e) => { if (CaptureMouse()) grab = e.GetPosition(this); };
        MouseMove += (_, e) =>
        {
            if (grab is not { } from) return;
            var to = e.GetPosition(this);
            Left += to.X - from.X;
            Top += to.Y - from.Y;
        };
        MouseLeftButtonUp += (_, _) => ReleaseMouseCapture();
        LostMouseCapture += (_, _) =>
        {
            if (grab is null) return;
            grab = null;
            ApplyScale(); // 可能拖到了另一块屏幕
            KeepOnScreen();
            (settings.Left, settings.Top) = (Left, Top);
            settings.Save();
        };
        SystemEvents.UserPreferenceChanged += (_, _) => Dispatcher.BeginInvoke(ApplyColors);
        SystemEvents.DisplaySettingsChanged += (_, _) => Dispatcher.BeginInvoke(() => { ApplyScale(); KeepOnScreen(); });
        SystemEvents.PowerModeChanged += (_, e) => { if (e.Mode == PowerModes.Resume) Dispatcher.BeginInvoke(RefreshEverything); };

        Every(TimeSpan.FromMinutes(5), () => RefreshAll(automatic: true));
        Every(TimeSpan.FromMinutes(10), providers.RefreshAll);
        Every(TimeSpan.FromSeconds(30), () =>
        {
            foreach (var c in cards) c.Render();
            foreach (var p in providers.Cards) p.Render();
        });

        geminiWatcher = new FileSystemWatcher(Settings.Folder, Path.GetFileName(Settings.GeminiFile));
        // 命令刚创建文件时内容还没写完，等一秒再读。
        FileSystemEventHandler saved = (_, _) => Dispatcher.BeginInvoke(async () =>
        {
            await Task.Delay(1000);
            if (settings.Gemini == GeminiMode.File) await CardOf("gemini").RefreshAsync();
        });
        geminiWatcher.Changed += saved;
        geminiWatcher.Created += saved;
        geminiWatcher.EnableRaisingEvents = true;

        RefreshEverything();
    }

    static void Every(TimeSpan interval, Action action)
    {
        var timer = new DispatcherTimer { Interval = interval };
        timer.Tick += (_, _) => action();
        timer.Start();
    }

    Card CardOf(string id) => cards.First(c => c.Vendor.Id == id);

    void RefreshAll(bool automatic = false)
    {
        foreach (var c in cards.Where(c => !settings.Hidden.Contains(c.Vendor.Id))) _ = c.RefreshAsync(automatic);
    }

    public void RefreshEverything()
    {
        RefreshAll();
        providers.RefreshAll();
    }

    void ShowProviders()
    {
        Providers.ItemsSource = providers.Visible.ToArray();
        ShowSections();
    }

    void ShowSections()
    {
        static Visibility Show(bool b) => b ? Visibility.Visible : Visibility.Collapsed;
        ColumnHeads.Visibility = Show(Cards.Items.Count > 0);
        Divider.Visibility = Show(Cards.Items.Count > 0 && Providers.Items.Count > 0);
    }

    public void ShowAgain()
    {
        Show();
        KeepOnScreen();
        // 没有置顶时可能被别的窗口挡住，借一次置顶把它带到前面。
        Topmost = true;
        Topmost = settings.Topmost;
    }

    public void ApplySettings()
    {
        Topmost = settings.Topmost;
        var visible = cards.Where(c => !settings.Hidden.Contains(c.Vendor.Id)).ToArray();
        if (Cards.ItemsSource is not Card[] old || !old.SequenceEqual(visible)) Cards.ItemsSource = visible;
        ShowSections();
        ApplyColors();
        ApplyScale();
        ApplyWindowStyles();
        settings.Save();
    }

    /// <summary>自动：高分屏却没有开系统缩放时放大，否则字会小得看不清。</summary>
    double Scale
    {
        get
        {
            if (settings.Scale is { } chosen) return chosen;
            var dpi = VisualTreeHelper.GetDpi(this).DpiScaleY;
            var handle = new WindowInteropHelper(this).Handle;
            // 悬浮窗所在的那块屏幕，不一定是主屏。
            var height = handle == 0 ? SystemParameters.PrimaryScreenHeight : System.Windows.Forms.Screen.FromHandle(handle).Bounds.Height / dpi;
            return height >= 2000 ? 1.5 : dpi <= 1 && height >= 1400 ? 1.25 : 1;
        }
    }

    void ApplyScale()
    {
        Width = 440 * Scale;
        Panel.LayoutTransform = new ScaleTransform(Scale, Scale);
        // 字小时按像素对齐更锐利，字大时按原字形更匀称。
        TextOptions.SetTextFormattingMode(this, VisualTreeHelper.GetDpi(this).DpiScaleX * Scale < 1.25 ? TextFormattingMode.Display : TextFormattingMode.Ideal);
    }

    /// <summary>只让底板透明，文字和进度条保持清楚。</summary>
    void ApplyColors()
    {
        var light = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 0) is 1;
        var ink = light ? Colors.Black : Colors.White;
        SolidColorBrush Ink(double alpha) => new(Color.FromArgb((byte)(alpha * 255), ink.R, ink.G, ink.B));
        var res = Application.Current.Resources; // 设置窗口也用这些颜色
        res["Primary"] = Ink(light ? 0.90 : 0.96);
        res["Tertiary"] = Ink(0.38);
        res["Tile"] = Ink(light ? 0.055 : 0.09);
        res["Secondary"] = Ink(light ? 0.60 : 0.66);
        res["Track"] = Ink(0.13);
        res["Hairline"] = Ink(0.10);
        var back = light ? Color.FromRgb(0xFA, 0xFA, 0xFC) : Color.FromRgb(0x1F, 0x20, 0x24);
        res["Solid"] = new SolidColorBrush(light ? Colors.White : Color.FromRgb(0x2B, 0x2C, 0x31));
        Panel.Background = new SolidColorBrush(Color.FromArgb((byte)(Math.Clamp(settings.Opacity, 0.2, 1) * 255), back.R, back.G, back.B));
    }

    // MARK: 位置

    void PlaceOnScreen()
    {
        var area = SystemParameters.WorkArea;
        Left = settings.Left ?? area.Right - Width - 24;
        Top = settings.Top ?? area.Top + 24;
    }

    /// <summary>拔掉显示器或内容变高后，保证窗口还够得着。</summary>
    void KeepOnScreen()
    {
        if (!IsLoaded) return;
        double left = SystemParameters.VirtualScreenLeft, top = SystemParameters.VirtualScreenTop;
        var x = Math.Clamp(Left, left, Math.Max(left, left + SystemParameters.VirtualScreenWidth - ActualWidth));
        var y = Math.Clamp(Top, top, Math.Max(top, top + SystemParameters.VirtualScreenHeight - ActualHeight));
        if (x != Left) Left = x;
        if (y != Top) Top = y;
    }

    // MARK: 窗口样式

    const int ExStyle = -20, Transparent = 0x20, ToolWindow = 0x80, NoActivate = 0x08000000;
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern nint GetWindowLongPtr(nint window, int index);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] static extern nint SetWindowLongPtr(nint window, int index, nint value);

    /// <summary>不进 Alt+Tab、点击不抢焦点；开启鼠标穿透后，点击会落到后面的窗口上。</summary>
    void ApplyWindowStyles()
    {
        var handle = new WindowInteropHelper(this).Handle;
        if (handle == 0) return;
        var style = GetWindowLongPtr(handle, ExStyle) | ToolWindow | NoActivate;
        SetWindowLongPtr(handle, ExStyle, settings.ClickThrough ? style | Transparent : style & ~Transparent);
    }

    // MARK: 按钮

    void OnRefresh(object sender, RoutedEventArgs e) => RefreshEverything();
    void OnProviderAction(object sender, RoutedEventArgs e)
    {
        var card = (ProviderCard)((FrameworkElement)sender).DataContext;
        if (card.Error?.NeedsKey == true || card.Config.Kind == ProviderKind.Manual) ProviderWindow.Edit(providers, card.Config);
        else _ = providers.RefreshAsync(card);
    }
    void OnSettings(object sender, RoutedEventArgs e) => OpenSettings();
    void OnHide(object sender, RoutedEventArgs e) => Hide();

    public void OpenSettings()
    {
        if (settingsWindow is null)
        {
            settingsWindow = new SettingsWindow(settings, this, cards, providers);
            settingsWindow.Closed += (_, _) => settingsWindow = null;
            settingsWindow.Show();
        }
        settingsWindow.Activate();
    }

    void OnAction(object sender, RoutedEventArgs e)
    {
        if (((FrameworkElement)sender).DataContext is not Card { Error: { } error } card) return;
        switch (error.Next)
        {
            case NextStep.Install: Install(card, false); break;
            case NextStep.Update: Install(card, true); break;
            case NextStep.SignIn: SignIn(card); break;
            case NextStep.Enable: EnableGemini(); break;
            case NextStep.CopyCommand: ShowGeminiCommand(); break;
            default: _ = card.RefreshAsync(); break;
        }
    }

    void Install(Card card, bool update)
    {
        var v = card.Vendor;
        if (PromptWindow.Ask($"{(update ? "更新" : "安装")} {v.ToolName}",
            $"{v.Name} 的剩余额度要通过官方的 {v.ToolName} 读取，这台电脑上{(update ? "的版本太旧，还不能查询额度" : "没有找到它")}。\n\n点「运行」会打开一个命令行窗口，运行下面这条官方命令。完成后按任意键关闭窗口。",
            update ? v.UpdateCommand : v.InstallCommand, "运行") == 0) RunThenRefresh(card, update ? v.Update : v.Install);
    }

    void SignIn(Card card)
    {
        var v = card.Vendor;
        if (PromptWindow.Ask($"登录 {v.Name}",
            $"会打开一个命令行窗口，运行 {v.ToolName} 自己的登录命令，你在浏览器里完成登录。\n\nToken Monitor 不会看到你的密码。",
            $"{Path.GetFileNameWithoutExtension(v.FindTool()) ?? v.Id} {v.LoginArguments}", "登录") == 0) RunThenRefresh(card, v.Login);
    }

    async void RunThenRefresh(Card card, Func<System.Diagnostics.Process?> run)
    {
        try
        {
            using var p = run();
            if (p is not null) await p.WaitForExitAsync();
        }
        catch (System.ComponentModel.Win32Exception) { }
        await card.RefreshAsync();
    }

    void EnableGemini()
    {
        var choice = PromptWindow.Ask("开启 Gemini",
            "显示的是 Google Antigravity 里的 Gemini 额度，不一定等于 Gemini 网页版的额度。有两种读法：\n\n" +
            "• 自动查询：每 5 分钟运行一次 Google 官方工具 agy。Google 开发者论坛上有回复说，由其他程序自动调用不受支持、有风险；Antigravity 条款写明的违规处罚是停用 Antigravity。\n\n" +
            "• 只读文件：你自己在 PowerShell 里运行查询命令，Token Monitor 只读保存下来的文件。没有上面的风险，但不会自动更新。",
            null, "自动查询", "只读文件");
        if (choice < 0) return;
        SetGemini(choice == 0 ? GeminiMode.Cli : GeminiMode.File);
        if (choice == 1) ShowGeminiCommand();
    }

    public void SetGemini(GeminiMode mode)
    {
        settings.Gemini = mode;
        settings.Save();
        _ = CardOf("gemini").RefreshAsync();
    }

    void ShowGeminiCommand() => PromptWindow.Ask("保存 Gemini 额度",
        "打开 PowerShell，运行下面这条命令。文件保存后，悬浮窗会自动更新。需要先装好并登录 Antigravity 命令行工具 agy。",
        "agy usage --json > \"$env:LOCALAPPDATA\\TokenMonitor\\gemini-usage.json\"");
}
