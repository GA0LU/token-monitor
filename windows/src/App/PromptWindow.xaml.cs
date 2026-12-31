using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;

namespace TokenMonitor;

/// <summary>说明一件事，可带一条命令和几个选择。</summary>
public partial class PromptWindow : Window
{
    int choice = -1;

    PromptWindow() => InitializeComponent();

    /// <returns>选中的按钮序号，取消或关闭是 -1。</returns>
    public static int Ask(string title, string body, string? command, params string[] choices)
    {
        var w = new PromptWindow { Title = title };
        w.Body.Text = body;
        w.Command.Text = command;
        if (command is null) w.CommandRow.Visibility = Visibility.Collapsed;
        for (var i = 0; i < choices.Length; i++) w.AddButton(choices[i], i, choices.Length == 1); // 并列的选择不突出其中一个
        w.AddButton(choices.Length == 0 ? "关闭" : "取消", -1, false);
        w.ShowDialog();
        return w.choice;
    }

    void AddButton(string text, int index, bool primary)
    {
        var b = new Button { Content = text, MinWidth = 84, Margin = new Thickness(8, 0, 0, 0), IsCancel = index < 0 };
        if (primary && TryFindResource("AccentButtonStyle") is Style accent) b.Style = accent;
        b.Click += (_, _) => { choice = index; Close(); };
        Choices.Children.Add(b);
    }

    void OnCopy(object sender, RoutedEventArgs e) => CopyButton.Content = Copy(Command.Text) ? "已复制" : "复制失败";

    public static bool Copy(string text)
    {
        try { Clipboard.SetDataObject(text, copy: true); return true; }
        catch (ExternalException) { return false; } // 剪贴板正被别的程序占用
    }
}
