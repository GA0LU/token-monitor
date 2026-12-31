using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TokenMonitor.Core;

namespace TokenMonitor;

/// <summary>添加的第一步：搜索并选择服务商。</summary>
public partial class PickerWindow : Window
{
    CatalogItem? chosen;

    public static void Add(ProviderStore store)
    {
        var w = new PickerWindow();
        w.ShowDialog();
        if (w.chosen is not { } item) return;
        // 搜不到才选「自己添加」时，把搜的字当作名称。
        var query = w.Query.Text.Trim();
        var typed = item.Group == ProviderGroup.Own && !Catalog.Items.Any(i => i.Matches(query)) ? query : null;
        ProviderWindow.Add(store, item, typed);
    }

    PickerWindow()
    {
        InitializeComponent();
        Query.TextChanged += (_, _) => Fill();
        Query.KeyDown += (_, e) => { if (e.Key == Key.Enter && Catalog.Search(Query.Text).FirstOrDefault() is { } first) Choose(first); };
        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) Close(); };
        Loaded += (_, _) => Query.Focus();
        Fill();
    }

    void Choose(CatalogItem item)
    {
        chosen = item;
        Close();
    }

    void Fill()
    {
        Hint.Visibility = Query.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        NoMatch.Visibility = Catalog.Items.Any(i => i.Matches(Query.Text)) ? Visibility.Collapsed : Visibility.Visible;
        List.Children.Clear();
        foreach (var group in Catalog.Search(Query.Text).GroupBy(i => i.Group))
        {
            var title = new TextBlock { Text = Catalog.Title(group.Key), FontSize = 13, Margin = new Thickness(2, 12, 0, 6) };
            title.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
            List.Children.Add(title);
            foreach (var item in group) List.Children.Add(Entry(item));
        }
        Scroller.ScrollToTop();
    }

    Button Entry(CatalogItem item)
    {
        var icon = TokenMonitor.Icon.For(new ProviderConfig(Guid.Empty, item.Kind, item.Name) { Brand = item.Icon });
        var note = new TextBlock { FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis, Text = item switch
        {
            { Kind: ProviderKind.Manual, Group: ProviderGroup.Models } => "没有查到余额接口，手动记录",
            { Kind: ProviderKind.OpenAiCosts or ProviderKind.ClaudeCosts or ProviderKind.TogetherCosts or ProviderKind.MistralCosts } => "只能查本月花费",
            { Kind: ProviderKind.StepPlan } => "套餐剩余额度",
            { Group: ProviderGroup.Plans } => "5 小时和 7 天限额",
            { Group: ProviderGroup.Clouds } => "整个云账号的余额",
            { Kind: ProviderKind.Custom } => "有查询地址的任何服务",
            { Kind: ProviderKind.Manual } => "没有接口，自己填余额",
            _ => "余额",
        } };
        note.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
        var text = new StackPanel { Children = { new TextBlock { Text = item.Name }, note } };
        var row = new DockPanel { Children = { new ContentPresenter { Content = icon, Margin = new Thickness(0, 0, 12, 0), VerticalAlignment = VerticalAlignment.Center }, text } };
        var button = new Button { Content = row, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(12, 8, 12, 8), Margin = new Thickness(0, 0, 0, 4) };
        System.Windows.Automation.AutomationProperties.SetName(button, item.Name);
        button.Click += (_, _) => Choose(item);
        return button;
    }
}
