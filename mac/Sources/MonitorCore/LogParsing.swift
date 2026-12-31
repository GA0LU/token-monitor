import Foundation

public struct TokenRecord: Equatable, Sendable {
    public var key: String
    public var date: Date
    public var model: String
    public var tokens: TokenCount
}

typealias JSON = [String: Any]

enum Parse {
    static func int(_ v: Any?) -> Int { max(0, (v as? NSNumber)?.intValue ?? 0) }
    static func double(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }
    // ISO8601DateFormatter 创建很慢，日志有几十万行，所以复用。只在引擎的串行上下文里使用。
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let plain = ISO8601DateFormatter()
    static func date(_ v: Any?) -> Date? {
        if let s = v as? String { return fractional.date(from: s) ?? plain.date(from: s) }
        if let n = (v as? NSNumber)?.doubleValue, n > 0 {
            return Date(timeIntervalSince1970: n > 100_000_000_000 ? n / 1000 : n)
        }
        return nil
    }
    static func object(_ data: Data) -> JSON? {
        (try? JSONSerialization.jsonObject(with: data)) as? JSON
    }
}

/// 逐行解析器。状态随文件保留，文件变长时只解析新增的行。
protocol LineParser {
    /// 行内必须含有其中之一才解析 JSON，跳过大段对话正文。
    static var needles: [Data] { get }
    init()
    mutating func parse(_ line: JSON) -> TokenRecord?
}

struct ClaudeLineParser: LineParser {
    static let needles = [Data("\"usage\"".utf8)]
    mutating func parse(_ line: JSON) -> TokenRecord? {
        guard line["type"] as? String == "assistant",
              let message = line["message"] as? JSON,
              let usage = message["usage"] as? JSON,
              let date = Parse.date(line["timestamp"]) else { return nil }
        let model = message["model"] as? String ?? "未知模型"
        if model == "<synthetic>" { return nil }
        let tokens = TokenCount(input: Parse.int(usage["input_tokens"]),
                                cacheRead: Parse.int(usage["cache_read_input_tokens"]),
                                cacheWrite: Parse.int(usage["cache_creation_input_tokens"]),
                                output: Parse.int(usage["output_tokens"]))
        // 同一条回复会按内容块写多行，用消息 id 去重。
        let id = message["id"] as? String
        let request = (line["requestId"] as? String) ?? (line["request_id"] as? String)
        let scope = request ?? (line["sessionId"] as? String) ?? ""
        let key = id.map { "\($0)|\(scope)" } ?? (line["uuid"] as? String) ?? "\(date.timeIntervalSince1970)|\(tokens.total)"
        return TokenRecord(key: key, date: date, model: model, tokens: tokens)
    }
}

struct CodexLineParser: LineParser {
    static let needles = [Data("token_count".utf8), Data("turn_context".utf8)]
    var model = "未知模型"
    var limits: LimitReading?

    mutating func parse(_ line: JSON) -> TokenRecord? {
        guard let payload = line["payload"] as? JSON else { return nil }
        if line["type"] as? String == "turn_context" {
            if let m = payload["model"] as? String { model = m }
            return nil
        }
        guard payload["type"] as? String == "token_count", let date = Parse.date(line["timestamp"]) else { return nil }
        if let raw = payload["rate_limits"] as? JSON, let reading = Self.limits(raw, at: date) { limits = reading }
        guard let info = payload["info"] as? JSON,
              let last = info["last_token_usage"] as? JSON,
              let total = info["total_token_usage"] as? JSON else { return nil }
        let input = Parse.int(last["input_tokens"])
        let cached = min(input, Parse.int(last["cached_input_tokens"]))
        // Codex 会重复写同一个计数，分支会话还会复制父会话的历史；累计值与本次值都相同就视为同一次。
        let fields = ["input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens", "total_tokens"]
        let key = (fields.map { "\(Parse.int(total[$0]))" } + fields.map { "\(Parse.int(last[$0]))" }).joined(separator: ",")
        return TokenRecord(key: key, date: date, model: model,
                           tokens: TokenCount(input: input - cached, cacheRead: cached, output: Parse.int(last["output_tokens"])))
    }

    static func limits(_ raw: JSON, at date: Date) -> LimitReading? {
        // 其他 limit_id 是某个模型单独的额度，不能当成总额度。
        if let id = raw["limit_id"] as? String, id != "codex" { return nil }
        let windows = ["primary", "secondary"].compactMap { name -> LimitWindow? in
            guard let w = raw[name] as? JSON, let used = Parse.double(w["used_percent"]) else { return nil }
            let reset = Parse.date(w["resets_at"]) ?? Parse.double(w["resets_in_seconds"]).map { date.addingTimeInterval($0) }
            return LimitWindow(minutes: Parse.int(w["window_minutes"]), usedPercent: used, resetsAt: reset)
        }
        return windows.isEmpty ? nil : LimitReading(windows: windows, observedAt: date, source: "Codex 本机会话日志")
    }
}

struct GrokLineParser: LineParser {
    static let needles = [Data("turn_completed".utf8)]
    var undated = 0

    mutating func parse(_ line: JSON) -> TokenRecord? {
        guard let params = line["params"] as? JSON,
              let update = params["update"] as? JSON,
              update["sessionUpdate"] as? String == "turn_completed",
              let usage = update["usage"] as? JSON else { return nil }
        let input = Parse.int(usage["inputTokens"])
        let read = min(input, Parse.int(usage["cachedReadTokens"]))
        let write = min(input - read, Parse.int(usage["cacheCreationTokens"]))
        let tokens = TokenCount(input: input - read - write, cacheRead: read, cacheWrite: write,
                                output: Parse.int(usage["outputTokens"]))
        let meta = params["_meta"] as? JSON
        let date = [line["timestamp"], params["timestamp"], update["timestamp"], meta?["timestamp"]]
            .lazy.compactMap { Parse.date($0) }.first
        guard let date else { undated += 1; return nil }
        let models = usage["modelUsage"] as? JSON
        let id = update["prompt_id"] as? String ?? "\(date.timeIntervalSince1970)|\(tokens.total)"
        return TokenRecord(key: id, date: date, model: models?.keys.sorted().first ?? "Grok", tokens: tokens)
    }
}

/// Gemini CLI 旧版是整份 JSON，新版是 JSONL，两种都认。
enum GeminiParser {
    static func records(_ data: Data, file: String) -> [TokenRecord] {
        var messages: [JSON] = []
        if let doc = Parse.object(data), let list = doc["messages"] as? [JSON] {
            messages = list
        } else {
            messages = data.split(separator: 10).compactMap { Parse.object(Data($0)) }
        }
        return messages.enumerated().compactMap { index, m in
            guard m["type"] as? String == "gemini", let t = m["tokens"] as? JSON,
                  let date = Parse.date(m["timestamp"]) else { return nil }
            let input = Parse.int(t["input"])
            let cached = min(input, Parse.int(t["cached"]))
            return TokenRecord(key: "\(file)|\(m["id"] as? String ?? "\(index)")", date: date,
                               model: m["model"] as? String ?? "Gemini",
                               tokens: TokenCount(input: input - cached + Parse.int(t["tool"]), cacheRead: cached,
                                                  output: Parse.int(t["output"]) + Parse.int(t["thoughts"])))
        }
    }
}
