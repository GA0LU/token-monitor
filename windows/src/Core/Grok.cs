using System.Buffers.Binary;
using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;

namespace TokenMonitor.Core;

/// <summary>
/// Grok 的每周额度。先让官方 grok 工具自己查（它的 /usage 用的就是这个请求），不用碰登录令牌。
/// 它不支持时才读 auth.json 里的令牌，向 grok.com 用量页的接口（未公开）查询；只读不改写，续期交给 grok 自己。
/// </summary>
public sealed class GrokProvider : ILimitProvider
{
    static readonly HttpClient Http = new(new HttpClientHandler { AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(20) };

    static string GrokHome => Environment.GetEnvironmentVariable("GROK_HOME") is { Length: > 0 } h ? h : Path.Combine(Cli.Home, ".grok");
    public static string? FindBinary() => Cli.Find("grok", Path.Combine(GrokHome, "bin", "grok.exe"));

    sealed class ExpiredException : Exception;

    public async Task<LimitReading> ReadAsync(CancellationToken ct)
    {
        var binary = FindBinary();
        LimitException? failed = null;
        if (binary is not null)
        {
            try { return await AskCliAsync(binary, ct); }
            catch (LimitException e) { failed = e; }
        }
        if (Token() is not { } token)
            throw binary is null ? new LimitException("没有找到 Grok 命令行工具", NextStep.Install)
                : failed!.Next == NextStep.SignIn ? failed
                : new LimitException("没有返回额度，请重新登录", NextStep.SignIn, $"{failed.Message} {failed.Detail}");
        try { return await RequestAsync(token, ct); }
        catch (ExpiredException) { throw new LimitException("Grok 登录已过期", binary is null ? NextStep.Install : NextStep.SignIn, $"{failed?.Message} {failed?.Detail}"); }
        catch (LimitException e) { throw new LimitException(e.Message, e.Next, $"{e.Detail}；{failed?.Message} {failed?.Detail}"); }
    }

    static Task<LimitReading> AskCliAsync(string binary, CancellationToken ct) => Cli.TalkAsync<LimitReading>(
        Cli.StartInfo(binary, "agent", "stdio"), "Grok",
        """{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}""",
        TimeSpan.FromSeconds(40), async (o, send) =>
        {
            if (o.Get("method") is not null || o.Num("id") is not { } id) return null;
            var error = o.Get("error");
            // 2.x 用 account/usage，1.x 用 billing。先问新的，没有这个方法（-32601）再问旧的。
            if (id == 2 && error?.Num("code") == -32601)
            {
                await send("""{"jsonrpc":"2.0","id":3,"method":"_x.ai/billing","params":{}}""");
                return null;
            }
            if (error is { } e) throw Failure(e);
            if (id == 1)
            {
                await send("""{"jsonrpc":"2.0","id":2,"method":"_x.ai/account/usage","params":{}}""");
                return null;
            }
            var reading = o.Get("result") is { } r ? id == 2 ? ParseUsage(r, DateTimeOffset.Now) : ParseBilling(r, DateTimeOffset.Now) : null;
            return reading ?? throw new LimitException("无法识别返回的额度", detail: o.Get("result")?.GetRawText());
        }, ct);

    /// <summary>形如 <c>{"kind":"planUsage","period":"weekly","usedPercent":12.5,"resetsAtMs":1799280000000}</c>。</summary>
    public static LimitReading? ParseUsage(JsonElement result, DateTimeOffset now)
    {
        var o = result.Get("result") ?? result;
        if (o.Num("usedPercent") is not { } used) return null;
        var minutes = o.Str("period") switch { "monthly" => 43200, "daily" => 1440, _ => 10080 };
        DateTimeOffset? reset = o.Num("resetsAtMs") is > 0 and < 253402300800000 and var ms ? DateTimeOffset.FromUnixTimeMilliseconds((long)ms) : null;
        return new LimitReading([new LimitWindow(minutes, Math.Clamp(used, 0, 100), reset)], now, "Grok 命令行工具");
    }

    /// <summary>-32000 是 ACP 规定的「需要登录」。</summary>
    public static LimitException Failure(JsonElement error)
    {
        var detail = $"{error.Num("code")} {error.Str("message")} {error.Get("data")}";
        return error.Num("code") == -32000 || detail.Contains("HTTP 401")
            ? new LimitException("需要登录 Grok", NextStep.SignIn, detail)
            : new LimitException("Grok 查询额度失败", detail: detail);
    }

    /// <summary>字段见 xai-org/grok-build 的 billing.rs。按月计的周期标成 30 天。</summary>
    public static LimitReading? ParseBilling(JsonElement result, DateTimeOffset now)
    {
        if ((result.Get("result") ?? result).Get("config") is not { } config) return null;
        var period = config.Get("currentPeriod");
        DateTimeOffset? end = DateTimeOffset.TryParse(period?.Str("end"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var t) ? t : null;
        // 值为 0 时会省略：周期仍有效而没有百分比，就是已用 0%。
        if ((config.Num("creditUsagePercent") ?? (end > now ? 0 : null)) is not { } used) return null;
        var minutes = period?.Str("type")?.Contains("MONTHLY") == true ? 43200 : 10080;
        return new LimitReading([new LimitWindow(minutes, Math.Clamp(used, 0, 100), end)], now, "Grok 命令行工具");
    }

    static string? Token()
    {
        var file = Environment.GetEnvironmentVariable("GROK_AUTH_PATH") is { Length: > 0 } p ? p : Path.Combine(GrokHome, "auth.json");
        try { return Token(File.ReadAllText(file)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    public static string? Token(string json)
    {
        if (Json.Parse(json) is not { ValueKind: System.Text.Json.JsonValueKind.Object } root) return null;
        return root.EnumerateObject()
            .OrderBy(p => p.Name.Contains("auth.x.ai") ? 0 : 1).ThenBy(p => p.Name, StringComparer.Ordinal) // 优先新版登录
            .Select(p => p.Value.Str("key")).FirstOrDefault(k => !string.IsNullOrEmpty(k));
    }

    static async Task<LimitReading> RequestAsync(string token, CancellationToken ct)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, "https://grok.com/grok_api_v2.GrokBuildBilling/GetGrokCreditsConfig");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        foreach (var (k, v) in new[] { ("Origin", "https://grok.com"), ("x-grpc-web", "1"), ("Connect-Protocol-Version", "1"), ("x-user-agent", "connect-es/2.1.1") })
            request.Headers.TryAddWithoutValidation(k, v);
        request.Headers.TryAddWithoutValidation("User-Agent", "TokenMonitor/0.2"); // .NET 默认不带，没有它容易被网站拦下
        request.Content = new ByteArrayContent(new byte[5]); // 空的 gRPC-Web 消息
        request.Content.Headers.ContentType = new MediaTypeHeaderValue("application/grpc-web+proto");
        try
        {
            using var response = await Http.SendAsync(request, ct);
            // 403 也可能是网站的防护页（返回网页），那不是登录过期。
            if (response.StatusCode == HttpStatusCode.Unauthorized
                || (response.StatusCode == HttpStatusCode.Forbidden && response.Content.Headers.ContentType?.MediaType != "text/html")) throw new ExpiredException();
            if (response.StatusCode != HttpStatusCode.OK) throw new LimitException($"Grok 额度接口返回错误 {(int)response.StatusCode}");
            // 登录失效时 gRPC 也返回 200，但没有数据帧。
            var message = Proto.GrpcWebMessage(await response.Content.ReadAsByteArrayAsync(ct)) ?? throw new ExpiredException();
            return Parse(message, DateTimeOffset.Now) ?? throw new LimitException("Grok 返回的额度格式无法识别");
        }
        catch (HttpRequestException) { throw new LimitException("连不上 grok.com"); }
        catch (TaskCanceledException) when (!ct.IsCancellationRequested) { throw new LimitException("grok.com 没有在 20 秒内返回"); }
    }

    /// <summary>字段号由实际返回反推：1.1 = 已用百分比，1.5.1 = 周期结束时间。</summary>
    public static LimitReading? Parse(byte[] message, DateTimeOffset now)
    {
        if (Proto.Fields(message).FirstOrDefault(f => f.Number == 1)?.Data is not { } config) return null;
        var fields = Proto.Fields(config);
        var seconds = fields.FirstOrDefault(f => f.Number == 5)?.Data is { } period ? Proto.Fields(period).FirstOrDefault(f => f.Number == 1)?.Varint : null;
        DateTimeOffset? reset = seconds is > 0 and < 253402300800 ? DateTimeOffset.FromUnixTimeSeconds((long)seconds) : null;
        // protobuf 会省略值为 0 的字段：周期仍有效而没有百分比，就是已用 0%。
        double? used = fields.FirstOrDefault(f => f.Number == 1)?.Float ?? (reset > now ? 0 : null);
        if (used is not { } u || !double.IsFinite(u)) return null;
        return new LimitReading([new LimitWindow(10080, Math.Clamp(u, 0, 100), reset)], now, "grok.com");
    }
}

/// <summary>只够读上面那个响应的 protobuf 解析。</summary>
public static class Proto
{
    public sealed record Field(int Number, ulong? Varint = null, float? Float = null, byte[]? Data = null);

    public static byte[]? GrpcWebMessage(byte[] b)
    {
        if (b.Length <= 5 || b[0] != 0) return null;
        var length = BinaryPrimitives.ReadUInt32BigEndian(b.AsSpan(1));
        return length == 0 || length > b.Length - 5 ? null : b[5..(int)(5 + length)];
    }

    public static List<Field> Fields(byte[] b)
    {
        var result = new List<Field>();
        var i = 0;
        ulong? Varint()
        {
            ulong v = 0;
            for (var shift = 0; i < b.Length && shift < 64; shift += 7)
            {
                var x = b[i++];
                v |= (ulong)(x & 0x7f) << shift;
                if ((x & 0x80) == 0) return v;
            }
            return null;
        }
        while (i < b.Length)
        {
            if (Varint() is not { } key) return result;
            var number = (int)(key >> 3);
            switch (key & 7)
            {
                case 0:
                    if (Varint() is not { } v) return result;
                    result.Add(new Field(number, Varint: v));
                    break;
                case 1:
                    if (b.Length - i < 8) return result;
                    i += 8;
                    break;
                case 2:
                    if (Varint() is not { } n || n > (ulong)(b.Length - i)) return result;
                    result.Add(new Field(number, Data: b[i..(i + (int)n)]));
                    i += (int)n;
                    break;
                case 5:
                    if (b.Length - i < 4) return result;
                    result.Add(new Field(number, Float: BinaryPrimitives.ReadSingleLittleEndian(b.AsSpan(i))));
                    i += 4;
                    break;
                default: return result;
            }
        }
        return result;
    }
}
