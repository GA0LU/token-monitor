import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Grok Build（由 Cursor 改名而来）与 Grok 共用的用量池。做法参考 TokenBar：用 app 保存的登录查 cursor.com 的用量汇总。
/// 默认关闭，由用户本人开启。令牌只在内存里，只发给 cursor.com；数据库只读打开，不续期、不改写。
struct SharedPoolLimits {
    let home: URL
    let fetch: HTTPFetch

    static func database(home: URL) -> URL? {
        ["Cursor", "Grok Build"].map { home.appendingPathComponent("Library/Application Support/\($0)/User/globalStorage/state.vscdb") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func read(now: Date = Date()) async throws -> LimitReading {
        guard let db = Self.database(home: home) else { throw LimitFailure("没有找到 Grok Build 的数据，请先安装并登录 Grok Build", .signIn) }
        let token = try Self.token(db)
        guard let cookie = Self.cookie(token) else { throw LimitFailure("Grok Build 的登录格式无法识别（\(Self.shape(token))）") }
        var r = URLRequest(url: URL(string: "https://cursor.com/api/usage-summary")!)
        r.setValue(cookie, forHTTPHeaderField: "Cookie")
        let (body, status) = try await fetch(r)
        switch status {
        case 200: break
        case 300..<400, 401, 403: throw LimitFailure("Grok Build 的登录已失效，请打开 Grok Build，让它更新登录后再刷新（HTTP \(status)）", .signIn)
        default: throw LimitFailure("cursor.com 用量接口返回错误 \(status)")
        }
        guard let o = Parse.object(body) else { throw LimitFailure("cursor.com 返回的内容无法识别") }
        guard let reading = Self.parse(o, at: now) else { throw LimitFailure("cursor.com 没有返回共享用量的百分比") }
        return reading
    }

    /// 只有返回里真的有百分比才算数，缺少时不能当成 0。
    static func parse(_ o: JSON, at now: Date) -> LimitReading? {
        guard let plan = (o["individualUsage"] as? JSON)?["plan"] as? JSON,
              let used = Parse.double(plan["totalPercentUsed"]), used.isFinite else { return nil }
        let start = Parse.date(o["billingCycleStart"]), end = Parse.date(o["billingCycleEnd"])
        let week: TimeInterval = 7 * 86400
        var reset = end, estimated: Bool?
        if let start, now >= start, end.map({ $0.timeIntervalSince(start) > 8 * 86400 }) ?? true {
            // 接口只给月度账单周期，每周重置时间按 7 天一段推算。
            let next = start.addingTimeInterval((floor(now.timeIntervalSince(start) / week) + 1) * week)
            reset = end.map { min($0, next) } ?? next
            estimated = true
        }
        return LimitReading(windows: [LimitWindow(minutes: 10080, usedPercent: min(max(used, 0), 100), resetsAt: reset, resetIsEstimated: estimated)],
                            observedAt: now, source: "cursor.com（Grok Build 共享用量池）")
    }

    static func cookie(_ token: String) -> String? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        // 只接受 JWT 字符，避免把意外内容拼进请求头。
        guard parts.count == 3, token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.=".contains($0)) }) else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload), let sub = Parse.object(data)?["sub"] as? String,
              let user = sub.split(separator: "|").last?.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) else { return nil }
        return "WorkosCursorSessionToken=\(user)%3A%3A\(token)"
    }

    /// 只描述形状，不含任何内容，用来判断厂商是否换了格式。
    static func shape(_ token: String) -> String {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).count
        let plain = token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.=".contains($0)) }
        return "\(parts) 段，\(plain ? "字符正常" : "含其他字符")"
    }

    /// 新版 Grok Build 用系统加密保存登录，值以这个前缀开头，密钥在钥匙串里。我们不解密。
    static let encryptedPrefix = "cursor-safe-storage:"

    static func token(_ db: URL) throws -> String {
        // app 没在运行时，只读方式打不开 WAL 模式的数据库，再用 immutable 方式；两种都不会写入。
        guard let raw = query(db.path) ?? query(URL(fileURLWithPath: db.path).absoluteString + "?immutable=1") else {
            throw LimitFailure("打不开 Grok Build 的数据文件（state.vscdb）")
        }
        guard !raw.isEmpty else { throw LimitFailure("Grok Build 里没有登录信息，可以改用 Grok 官方命令行工具登录", .signIn) }
        guard !raw.hasPrefix(encryptedPrefix) else {
            throw LimitFailure("新版 Grok Build 把登录加密保存了，读不到。用 Grok 官方命令行工具登录一次就能显示", .signIn)
        }
        return raw
    }

    /// nil 表示数据库打不开，空字符串表示没有这个键。
    private static func query(_ target: String) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = ["-readonly", "-cmd", ".timeout 2000", target, "SELECT value FROM ItemTable WHERE key='cursorAuth/accessToken'"]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\"").union(.whitespacesAndNewlines))
    }

    // MARK: 网络

    static let live: HTTPFetch = { request in
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c, delegate: StayOnCursor(), delegateQueue: nil)
    }()

    static func mayFollow(_ url: URL?) -> Bool { url?.scheme == "https" && ["cursor.com", "www.cursor.com"].contains(url?.host ?? "") }

    private final class StayOnCursor: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(SharedPoolLimits.mayFollow(request.url) ? request : nil)
        }
    }
}
