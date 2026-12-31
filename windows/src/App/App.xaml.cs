using System.Windows;
using System.Windows.Threading;
using TokenMonitor.Core;
using Forms = System.Windows.Forms;

namespace TokenMonitor;

public partial class App : Application
{
    Mutex? instance;
    EventWaitHandle? showSignal;
    Forms.NotifyIcon? tray;
    FloatingWindow? window;

    // 标明内容是中文，系统才会用中文字形。
    static App()
    {
        FrameworkElement.LanguageProperty.OverrideMetadata(typeof(FrameworkElement),
            new FrameworkPropertyMetadata(System.Windows.Markup.XmlLanguage.GetLanguage("zh-CN")));
        // 界面只有中文，日历和日期也跟着用中文，不随系统区域变。
        var zh = System.Globalization.CultureInfo.GetCultureInfo("zh-CN");
        System.Globalization.CultureInfo.CurrentCulture = System.Globalization.CultureInfo.CurrentUICulture = zh;
        System.Globalization.CultureInfo.DefaultThreadCurrentCulture = System.Globalization.CultureInfo.DefaultThreadCurrentUICulture = zh;
    }

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        instance = new Mutex(true, @"Local\TokenMonitor.Instance", out var first);
        showSignal = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\TokenMonitor.Show");
        if (!first && !e.Args.Contains("--dev")) // --dev：调试时与已经在运行的那一个并存
        {
            showSignal.Set(); // 已经在运行：让那一个显示出来
            Shutdown();
            return;
        }

        var settings = Settings.Load();
        var demo = e.Args.Contains("--demo");
        if (!demo && Settings.AutoStart) Settings.AutoStart = true; // 换了新版或挪了位置，开机启动跟着指向现在这个
        var vendors = demo ? Demo.Vendors(settings) : Vendor.All(settings);
        var providers = demo ? ProviderStore.Demo(settings) : new ProviderStore(settings);
        window = new FloatingWindow(settings, [.. vendors.Select(v => new Card(v))], providers, demo);
        ThreadPool.RegisterWaitForSingleObject(showSignal, (_, _) => Dispatcher.BeginInvoke(window.ShowAgain), null, Timeout.Infinite, false);
        BuildTray(settings);
        window.Show();
        if (e.Args.Contains("--settings")) window.OpenSettings();
    }

    void BuildTray(Settings settings)
    {
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("显示悬浮窗", null, (_, _) => window!.ShowAgain());
        menu.Items.Add("立即刷新", null, (_, _) => window!.RefreshEverything());
        var through = new Forms.ToolStripMenuItem("鼠标穿透") { CheckOnClick = true };
        through.Click += (_, _) => { settings.ClickThrough = through.Checked; window!.ApplySettings(); };
        menu.Items.Add(through);
        menu.Items.Add("设置…", null, (_, _) => window!.OpenSettings());
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("退出", null, (_, _) => Shutdown());
        menu.Opening += (_, _) => through.Checked = settings.ClickThrough;

        using var icon = GetResourceStream(new Uri("app.ico", UriKind.Relative)).Stream;
        tray = new Forms.NotifyIcon { Icon = new System.Drawing.Icon(icon, Forms.SystemInformation.SmallIconSize), Text = "Token Monitor", ContextMenuStrip = menu, Visible = true };
        tray.MouseClick += (_, a) => { if (a.Button == Forms.MouseButtons.Left) window!.ShowAgain(); };
    }

    protected override void OnExit(ExitEventArgs e)
    {
        tray?.Dispose(); // 不清理的话，图标会残留在托盘里
        base.OnExit(e);
    }
}

/// <summary>--demo：用示例数字看界面，窗口上会标明「示例」。</summary>
static class Demo
{
    sealed class Fake(params LimitWindow[] windows) : ILimitProvider
    {
        public Task<LimitReading> ReadAsync(CancellationToken ct) => Task.FromResult(new LimitReading(windows, DateTimeOffset.Now, "示例"));
    }

    public static Vendor[] Vendors(Settings settings)
    {
        LimitWindow W(int minutes, double left, double hours) => new(minutes, 100 - left, DateTimeOffset.Now.AddHours(hours));
        ILimitProvider[] fakes = [new Fake(W(300, 82, 3.2), W(10080, 95, 121)), new Fake(W(300, 24, 1.1), W(10080, 61, 80)), new Fake(W(300, 7, 0.4), W(10080, 48, 50)), new Fake(W(10080, 96, 100))];
        return [.. Vendor.All(settings).Zip(fakes, (v, f) => v with { Provider = f })];
    }
}
