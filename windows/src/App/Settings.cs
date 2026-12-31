using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Win32;
using TokenMonitor.Core;

namespace TokenMonitor;

/// <summary>只有外观和开关，不含任何登录信息。</summary>
public sealed class Settings
{
    public double Opacity { get; set; } = 0.78;
    /// <summary>界面放大倍数，为空时按屏幕自动决定。</summary>
    public double? Scale { get; set; }
    public bool Topmost { get; set; } = true;
    public bool ClickThrough { get; set; }
    public double? Left { get; set; }
    public double? Top { get; set; }
    public GeminiMode Gemini { get; set; } = GeminiMode.Off;
    public HashSet<string> Hidden { get; set; } = [];
    /// <summary>自定义服务商。密钥不在这里，在 Windows 凭据管理器里。</summary>
    public List<ProviderConfig> Providers { get; set; } = [];

    public static readonly string Folder = Path.Combine(Cli.LocalAppData, "TokenMonitor");
    public static readonly string GeminiFile = Path.Combine(Folder, "gemini-usage.json");
    static readonly string FilePath = Path.Combine(Folder, "settings.json");
    public static readonly JsonSerializerOptions Options = new() { WriteIndented = true, Converters = { new JsonStringEnumConverter() } };

    public static Settings Load()
    {
        Directory.CreateDirectory(Folder);
        try { return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath), Options) ?? new(); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return new(); }
    }

    public void Save()
    {
        WriteFile(FilePath, JsonSerializer.Serialize(this, Options));
    }

    /// <summary>先写临时文件再替换，中途断电也不会留下半个文件。</summary>
    public static void WriteFile(string path, string text)
    {
        try
        {
            File.WriteAllText(path + ".tmp", text);
            File.Move(path + ".tmp", path, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run", RunName = "TokenMonitor";

    public static bool AutoStart
    {
        get { using var k = Registry.CurrentUser.OpenSubKey(RunKey); return k?.GetValue(RunName) is not null; }
        set
        {
            using var k = Registry.CurrentUser.CreateSubKey(RunKey);
            if (value) k.SetValue(RunName, $"\"{Environment.ProcessPath}\"");
            else k.DeleteValue(RunName, throwOnMissingValue: false);
        }
    }
}
