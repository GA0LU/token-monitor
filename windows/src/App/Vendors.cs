using System.Diagnostics;
using TokenMonitor.Core;

namespace TokenMonitor;

/// <summary>一家厂商：怎么读额度，以及怎么安装和登录它的官方命令行工具。</summary>
public sealed record Vendor(string Id, string Name, Icon Icon, ILimitProvider Provider,
    string ToolName, Func<string?> FindTool, string InstallCommand, string LoginArguments)
{
    public static Vendor[] All(Settings settings) =>
    [
        new("claude", "Claude", Icon.Of("claude"), new ClaudeProvider(),
            "Claude Code", ClaudeProvider.FindBinary, "irm https://claude.ai/install.ps1 | iex", "auth login"),
        new("openai", "OpenAI", Icon.Of("openai"), new CodexProvider(),
            "Codex", CodexProvider.FindBinary, "irm https://chatgpt.com/codex/install.ps1 | iex", "login"),
        new("gemini", "Gemini", Icon.Of("gemini"), new GeminiProvider(() => settings.Gemini, Settings.GeminiFile),
            "Antigravity 命令行工具", GeminiProvider.FindBinary, "irm https://antigravity.google/cli/install.ps1 | iex", "login"),
        new("grok", "Grok", Icon.Of("grok"), new GrokProvider(),
            "Grok 命令行工具", GrokProvider.FindBinary, "irm https://x.ai/cli/unified/install.ps1 | iex", "login --oauth"),
    ];

    /// <summary>在看得见的命令行窗口里运行，过程和提示都由官方工具显示。</summary>
    public Process? Install() => Console($"powershell.exe -NoProfile -ExecutionPolicy Bypass -Command \"{InstallCommand}\"");

    /// <summary>用 npm 装的就用 npm 更新，免得同一个工具装出两份。</summary>
    public string UpdateCommand => FindTool() is { } tool && tool.EndsWith(@"\npm\claude.cmd", StringComparison.OrdinalIgnoreCase)
        ? "npm install -g @anthropic-ai/claude-code@latest" : InstallCommand;
    public Process? Update() => UpdateCommand == InstallCommand ? Install() : Console(UpdateCommand);
    public Process? Login() => FindTool() is { } tool ? Console($"\"{tool}\" {LoginArguments}") : null;

    static Process? Console(string command)
    {
        var info = new ProcessStartInfo("cmd.exe", $"/d /s /c \"{command} & echo. & pause\"") { UseShellExecute = false, WorkingDirectory = Cli.Home };
        Cli.UseSystemProxy(info);
        return Process.Start(info);
    }
}
