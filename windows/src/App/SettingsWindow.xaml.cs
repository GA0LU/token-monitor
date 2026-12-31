using System.Windows;
using System.Windows.Controls;
using TokenMonitor.Core;

namespace TokenMonitor;

public partial class SettingsWindow : Window
{
    readonly Card[] cards;
    readonly ProviderStore providers;

    public SettingsWindow(Settings settings, FloatingWindow floating, Card[] cards, ProviderStore providers)
    {
        InitializeComponent();
        this.cards = cards;
        this.providers = providers;
        Scroller.MaxHeight = SystemParameters.WorkArea.Height - 60;
        providers.Changed += ShowProviders;
        Closed += (_, _) => providers.Changed -= ShowProviders;
        ShowProviders();
        VersionText.Text = "版本 " + typeof(App).Assembly.GetName().Version?.ToString(3);

        // 先填好当前值再挂事件，免得打开设置就触发保存。改动立即生效。
        OpacitySlider.Value = settings.Opacity * 100;
        OpacityText.Text = $"{OpacitySlider.Value:0}%";
        OpacitySlider.ValueChanged += (_, e) =>
        {
            settings.Opacity = e.NewValue / 100;
            OpacityText.Text = $"{e.NewValue:0}%";
            floating.ApplySettings();
        };
        double?[] scales = [null, 1, 1.25, 1.5, 1.75, 2, 2.5];
        ScaleBox.ItemsSource = scales.Select(s => s is null ? "自动" : $"{s * 100:0}%");
        ScaleBox.SelectedIndex = Math.Max(0, Array.IndexOf(scales, settings.Scale));
        ScaleBox.SelectionChanged += (_, _) => { settings.Scale = scales[ScaleBox.SelectedIndex]; floating.ApplySettings(); };
        Bind(TopmostBox, settings.Topmost, v => { settings.Topmost = v; floating.ApplySettings(); });
        Bind(ThroughBox, settings.ClickThrough, v => { settings.ClickThrough = v; floating.ApplySettings(); });
        Bind(AutoStartBox, Settings.AutoStart, v => Settings.AutoStart = v);
        foreach (var c in cards)
        {
            var box = Line(VendorBoxes, c.Vendor.Icon, c.Vendor.Name);
            Bind(box, !settings.Hidden.Contains(c.Vendor.Id), v =>
            {
                if (v) settings.Hidden.Remove(c.Vendor.Id); else settings.Hidden.Add(c.Vendor.Id);
                floating.ApplySettings();
                if (v) _ = c.RefreshAsync();
            });
        }
        GeminiBox.SelectedIndex = (int)settings.Gemini;
        GeminiBox.SelectionChanged += (_, _) => floating.SetGemini((GeminiMode)GeminiBox.SelectedIndex);
        // 托盘菜单和卡片按钮也能改这两项，切回来时对齐。
        Activated += (_, _) => { ThroughBox.IsChecked = settings.ClickThrough; GeminiBox.SelectedIndex = (int)settings.Gemini; };
    }

    void OnAddProvider(object sender, RoutedEventArgs e) => PickerWindow.Add(providers);

    void ShowProviders()
    {
        NoProviders.Visibility = providers.Cards.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        ProviderRows.Children.Clear();
        foreach (var card in providers.Cards)
        {
            var box = Line(ProviderRows, card.Icon, card.Config.Name);
            var row = (DockPanel)box.Parent;
            void Button(string text, Action action)
            {
                var b = new Button { Content = text, Margin = new Thickness(6, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
                b.Click += (_, _) => action();
                DockPanel.SetDock(b, Dock.Right);
                row.Children.Insert(row.Children.Count - 1, b); // 名称占剩下的宽度，要排在最后
            }
            Button("删除", () =>
            {
                if (PromptWindow.Ask($"删除「{card.Config.Name}」？", $"会删除「{card.Config.Name}」的设置，同时删除这台电脑上保存的密钥和花费记录。", null, "删除") == 0) providers.Delete(card);
            });
            Button("编辑", () => ProviderWindow.Edit(providers, card.Config));
            if (card != providers.Cards[0]) Button("上移", () => providers.MoveUp(card));
            Bind(box, providers.IsShown(card), v => providers.Show(card, v));
        }
    }

    /// <summary>一行：图标、名称，右侧是开关。</summary>
    CheckBox Line(Panel parent, Icon icon, string name)
    {
        if (parent.Children.Count > 0) parent.Children.Add(new Border { Style = (Style)Resources["Rule"] });
        var box = new CheckBox { Style = (Style)Resources["Switch"], Margin = new Thickness(12, 0, 0, 0) };
        System.Windows.Automation.AutomationProperties.SetName(box, "显示 " + name);
        var row = new DockPanel { Style = (Style)Resources["Line"] };
        row.Children.Add(box);
        row.Children.Add(new ContentPresenter { Content = icon, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) });
        row.Children.Add(new TextBlock { Text = name, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center });
        parent.Children.Add(row);
        return box;
    }

    static void Bind(CheckBox box, bool value, Action<bool> set)
    {
        box.IsChecked = value;
        box.Click += (_, _) => set(box.IsChecked == true);
    }

    void OnDiagnostics(object sender, RoutedEventArgs e) =>
        DiagnosticsButton.Content = PromptWindow.Copy(Diagnostics.Text(cards, providers.Cards)) ? "已复制" : "复制失败";
}
