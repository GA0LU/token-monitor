import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct LimitFailure: LocalizedError {
    public static let chromeBlocked = "还差一步：在系统设置里允许 Token Monitor 读取 Chrome 的数据"
    public var errorDescription: String?
    public var step: SetupStep
    init(_ m: String, _ step: SetupStep = .retry) { errorDescription = m; self.step = step }
}

/// Grok 的每周额度，与 grok.com 用量页和 Grok CLI 用的是同一个接口（未公开）。做法来自 TokenBar。
/// 只读 `~/.grok/auth.json`，从不改写：令牌每次续期都会轮换，两边同时续期会让 CLI 掉登录，所以过期时交给 CLI 自己续。
public struct GrokLimits {
    let home: URL
    let fetch: HTTPFetch

    private struct Expired: Error {}

    func read(now: Date = Date()) async throws -> LimitReading? {
        guard let token = Self.token(home: home) else { return nil }
        do { return try await request(token, now) } catch is Expired {
            guard let binary = Self.findBinary(home: home) else { throw LimitFailure("Grok 登录已过期，请重新登录", .signIn) }
            Self.letCLIRenew(binary)
            guard let renewed = Self.token(home: home) else { throw LimitFailure("Grok 登录已过期，请重新登录", .signIn) }
            do { return try await request(renewed, now) } catch is Expired {
                throw LimitFailure("Grok 登录已过期，请重新登录", .signIn)
            }
        }
    }

    static func token(home: URL) -> String? {
        guard let data = try? Data(contentsOf: home.appendingPathComponent(".grok/auth.json")),
              let root = Parse.object(data) else { return nil }
        let entries = root.sorted { a, b in // 优先新版登录，排除旧的 sign-in 项
            (a.key.contains("auth.x.ai") ? 0 : 1, a.key) < (b.key.contains("auth.x.ai") ? 0 : 1, b.key)
        }
        return entries.lazy.compactMap { ($0.value as? JSON)?["key"] as? String }.first { !$0.isEmpty }
    }

    private func request(_ token: String, _ now: Date) async throws -> LimitReading {
        var r = URLRequest(url: URL(string: "https://grok.com/grok_api_v2.GrokBuildBilling/GetGrokCreditsConfig")!)
        r.httpMethod = "POST"
        for (k, v) in ["Authorization": "Bearer \(token)", "Origin": "https://grok.com",
                       "Content-Type": "application/grpc-web+proto", "x-grpc-web": "1",
                       "Connect-Protocol-Version": "1", "x-user-agent": "connect-es/2.1.1"] { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = Data([0, 0, 0, 0, 0]) // 空的 gRPC-Web 消息
        let (body, status) = try await fetch(r)
        if status == 401 || status == 403 { throw Expired() }
        guard status == 200 else { throw LimitFailure("Grok 额度接口返回错误 \(status)") }
        // 登录失效时 gRPC 也返回 200，但没有数据帧。
        guard let message = Proto.grpcWebMessage(body) else { throw Expired() }
        guard let reading = Self.parse(message, at: now) else { throw LimitFailure("Grok 返回的额度格式无法识别") }
        return reading
    }

    /// 字段号由实际返回反推：1.1 = 已用百分比，1.5.1 = 周期结束时间。
    static func parse(_ message: Data, at now: Date) -> LimitReading? {
        guard let config = Proto.fields(message).first(where: { $0.number == 1 })?.data else { return nil }
        let fields = Proto.fields(config)
        let reset = fields.first { $0.number == 5 }?.data
            .flatMap { Proto.fields($0).first { $0.number == 1 }?.varint }.map { Date(timeIntervalSince1970: Double($0)) }
        // protobuf 会省略值为 0 的字段：周期仍有效而没有百分比，就是 0%。
        let percent: Double
        if let p = fields.first(where: { $0.number == 1 })?.float { percent = Double(p) }
        else if let reset, reset > now { percent = 0 }
        else { return nil }
        guard percent.isFinite else { return nil }
        return LimitReading(windows: [LimitWindow(minutes: 10080, usedPercent: min(max(percent, 0), 100), resetsAt: reset)],
                            observedAt: now, source: "grok.com")
    }

    public static func findBinary(home: URL) -> URL? {
        [home.path + "/.grok/bin/grok", home.path + "/.local/bin/grok", "/opt/homebrew/bin/grok", "/usr/local/bin/grok"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// 在终端里运行官方登录。只看登录文件在不在，不看内容。
    public static func loginScript(binary: URL) -> String { TerminalScript.make(binary, ["login", "--oauth"], intro: "正在打开 Grok 官方登录，请在浏览器里完成。") }
    public static func loginDate(home: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: home.appendingPathComponent(".grok/auth.json").path))?[.modificationDate] as? Date
    }

    /// 让 CLI 启动并查一次账单，它会顺带续期登录。结果不用，只等它完成。
    private static func letCLIRenew(_ binary: URL) {
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = binary
        p.arguments = ["agent", "stdio"]
        p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12, execute: killer)
        defer { killer.cancel(); try? input.fileHandleForWriting.close(); if p.isRunning { p.terminate() } }
        let requests = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}"# + "\n"
            + #"{"jsonrpc":"2.0","id":2,"method":"_x.ai/billing","params":{}}"# + "\n"
        try? input.fileHandleForWriting.write(contentsOf: Data(requests.utf8))
        var buffer = Data()
        while true {
            let d = output.fileHandleForReading.availableData
            if d.isEmpty { return }
            buffer.append(d)
            if buffer.split(separator: 10).contains(where: { (Parse.object(Data($0))?["id"] as? NSNumber)?.intValue == 2 }) { return }
        }
    }
}

/// 只够读上面那个响应的 protobuf 解析。
enum Proto {
    struct Field { var number: Int; var varint: UInt64?; var float: Float?; var data: Data? }

    static func grpcWebMessage(_ body: Data) -> Data? {
        let b = [UInt8](body)
        guard b.count > 5, b[0] == 0 else { return nil }
        let length = b[1...4].reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, 5 + length <= b.count else { return nil }
        return Data(b[5..<(5 + length)])
    }

    static func fields(_ message: Data) -> [Field] {
        let b = [UInt8](message)
        var out: [Field] = [], i = 0
        func varint() -> UInt64? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while i < b.count, shift < 64 {
                let byte = b[i]; i += 1
                v |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return v }
                shift += 7
            }
            return nil
        }
        while i < b.count {
            guard let key = varint() else { return out }
            var f = Field(number: Int(truncatingIfNeeded: key >> 3))
            switch key & 7 {
            case 0: guard let v = varint() else { return out }; f.varint = v
            case 1: guard b.count - i >= 8 else { return out }; i += 8
            case 2:
                guard let n = varint(), n <= UInt64(b.count - i) else { return out }
                f.data = Data(b[i..<(i + Int(n))]); i += Int(n)
            case 5:
                guard b.count - i >= 4 else { return out }
                f.float = Float(bitPattern: (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[i + $1]) << (8 * UInt32($1)) }); i += 4
            default: return out
            }
            out.append(f)
        }
        return out
    }
}

/// 交给「终端」运行的一次性脚本。
public enum TerminalScript {
    public static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    public static func make(_ binary: URL, _ arguments: [String], intro: String) -> String {
        let command = ([binary.path] + arguments).map { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) } ? $0 : quote($0) }.joined(separator: " ")
        return "#!/bin/zsh\nclear\necho \(quote(intro))\n\(command) && echo '完成，可以关闭这个窗口。'\n"
    }
}
