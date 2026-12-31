using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace TokenMonitor.Core;

/// <summary>寻找并运行各家的官方命令行程序。登录由它们自己处理。</summary>
public static class Cli
{
    static string Folder(Environment.SpecialFolder f) => Environment.GetFolderPath(f);
    public static string Home => Folder(Environment.SpecialFolder.UserProfile);
    public static string LocalAppData => Folder(Environment.SpecialFolder.LocalApplicationData);
    public static string AppData => Folder(Environment.SpecialFolder.ApplicationData);

    /// <summary>先看已知安装位置，再看 PATH。</summary>
    public static string? Find(string name, params string[] known)
    {
        // 安装程序刚改过的 PATH 只写进了注册表，本进程的环境变量还是旧的，所以两处都看。
        var path = new[] { EnvironmentVariableTarget.Process, EnvironmentVariableTarget.User }
            .SelectMany(t => (Environment.GetEnvironmentVariable("PATH", t) ?? "").Split(Path.PathSeparator))
            .Select(d => Environment.ExpandEnvironmentVariables(d.Trim().Trim('"')))
            .Where(Path.IsPathFullyQualified);
        var folders = path.Append(Path.Combine(LocalAppData, "Microsoft", "WinGet", "Links")).Append(Path.Combine(AppData, "npm"));
        return known.Concat(folders.SelectMany(d => new[] { Path.Combine(d, name + ".exe"), Path.Combine(d, name + ".cmd") }))
            .FirstOrDefault(File.Exists);
    }

    /// <summary>空目录里没有项目设置，不会触发项目的 hook 或 MCP。</summary>
    static string EmptyDirectory()
    {
        var dir = Path.Combine(Path.GetTempPath(), "token-monitor-empty");
        Directory.CreateDirectory(dir);
        return dir;
    }

    public static ProcessStartInfo StartInfo(string binary, params string[] args)
    {
        var info = new ProcessStartInfo
        {
            WorkingDirectory = EmptyDirectory(),
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8,
        };
        if (binary.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase))
        {
            // npm 装的是 .cmd，要由 cmd.exe 运行。/s 让它只去掉最外层引号。参数都是本程序写死的。
            info.FileName = "cmd.exe";
            info.Arguments = $"/d /s /c \"\"{binary}\" {string.Join(' ', args.Select(a => a.Contains(' ') ? $"\"{a}\"" : a))}\"";
        }
        else
        {
            info.FileName = binary;
            foreach (var a in args) info.ArgumentList.Add(a);
        }
        UseSystemProxy(info);
        return info;
    }

    /// <summary>
    /// 这些命令行工具大多只认环境变量里的代理，不看 Windows 的系统代理。用户只设了系统代理时，
    /// 它们登录过也连不上服务器，所以把系统代理转告给它们。用户自己设过的变量不动。
    /// </summary>
    public static void UseSystemProxy(ProcessStartInfo info)
    {
        var names = new[] { "HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy" };
        if (names.Any(n => !string.IsNullOrEmpty(Environment.GetEnvironmentVariable(n)))) return;
        var target = new Uri("https://api.anthropic.com");
        if (HttpClient.DefaultProxy.IsBypassed(target) || HttpClient.DefaultProxy.GetProxy(target) is not { } proxy) return;
        info.Environment["HTTPS_PROXY"] = info.Environment["HTTP_PROXY"] = proxy.AbsoluteUri.TrimEnd('/');
        if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable("NO_PROXY"))) info.Environment["NO_PROXY"] = "localhost,127.0.0.1,::1";
    }

    public sealed record Result(int ExitCode, string Output, string Error);

    public static Task<Result> RunAsync(string binary, string[] args, TimeSpan timeout, CancellationToken ct) =>
        RunAsync(StartInfo(binary, args), binary, timeout, ct);

    public static async Task<Result> RunAsync(ProcessStartInfo info, string binary, TimeSpan timeout, CancellationToken ct)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(timeout);
        using var p = Start(info);
        try
        {
            p.StandardInput.Close(); // 没登录时让它立刻退出，不等人输入
            var output = p.StandardOutput.ReadToEndAsync(limit.Token);
            var error = p.StandardError.ReadToEndAsync(limit.Token);
            await p.WaitForExitAsync(limit.Token);
            return new Result(p.ExitCode, await output, await error);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw TimedOut(binary, timeout, ""); }
        finally { Stop(p); }
    }

    /// <summary>
    /// 与一行一条 JSON 的服务对话：先发 first，之后每收到一条就交给 handle，它可以再发，返回非空就结束。
    /// </summary>
    public static async Task<T> TalkAsync<T>(ProcessStartInfo info, string name, string first, TimeSpan timeout,
        Func<JsonElement, Func<string, Task>, Task<T?>> handle, CancellationToken ct) where T : class
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(timeout);
        using var p = Start(info);
        var errors = new StringBuilder();
        p.ErrorDataReceived += (_, e) => { lock (errors) if (errors.Length < 2000) errors.Append(e.Data).Append(' '); }; // 持续读走，免得写满后卡住
        p.BeginErrorReadLine();
        string Errors() { lock (errors) return errors.ToString(); }
        try
        {
            async Task Send(string json)
            {
                await p.StandardInput.WriteAsync((json + "\n").AsMemory(), limit.Token);
                await p.StandardInput.FlushAsync(limit.Token);
            }
            await Send(first);
            while (await p.StandardOutput.ReadLineAsync(limit.Token) is { } line)
                if (Json.Parse(line) is { } message && await handle(message, Send) is { } result) return result;
            throw new LimitException(name + " 没有返回额度就退出了", detail: Errors());
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw TimedOut(name, timeout, Errors()); }
        catch (IOException) { throw new LimitException(name + " 没有返回额度就退出了", detail: Errors()); }
        finally { Stop(p); }
    }

    static LimitException TimedOut(string binary, TimeSpan timeout, string detail) =>
        new($"{timeout.TotalSeconds:0} 秒没有返回，请检查网络", detail: $"{Path.GetFileNameWithoutExtension(binary)} {detail}");

    public static Process Start(ProcessStartInfo info)
    {
        try { return Process.Start(info) ?? throw new LimitException("无法启动 " + Path.GetFileName(info.FileName)); }
        catch (System.ComponentModel.Win32Exception e) { throw new LimitException($"无法启动 {Path.GetFileName(info.FileName)}：{e.Message}"); }
    }

    /// <summary>只结束本程序自己启动的进程和它的子进程。</summary>
    public static void Stop(Process p)
    {
        try { if (!p.HasExited) p.Kill(entireProcessTree: true); }
        catch (Exception) { } // 结果已经拿到，清理失败不能盖掉它
    }
}
