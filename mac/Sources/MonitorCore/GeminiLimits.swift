import Foundation

/// 解析 gemini.google.com/usage 页面背后的接口（未公开）。做法来自 TokenBar。
enum GeminiUsageParser {
    static func parse(_ data: Data, at now: Date) throws -> LimitReading {
        var rows: [Any] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.hasPrefix("[") {
            guard let a = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [Any] else { continue }
            if a.first is [Any] { rows += a } else { rows.append(a) }
        }
        guard let rpc = rows.lazy.compactMap({ $0 as? [Any] })
            .first(where: { $0.count > 2 && $0[0] as? String == "wrb.fr" && $0[1] as? String == "jSf9Qc" }) else {
            throw LimitFailure("Gemini 返回的额度格式无法识别")
        }
        guard let payload = rpc[2] as? String,
              let object = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [Any] else {
            throw LimitFailure("Gemini 没有返回额度，可能需要重新登录 Google", .signIn)
        }
        var found: [Int: LimitWindow] = [:]
        collect(object, into: &found)
        let windows = found.values.sorted { $0.minutes < $1.minutes }
        guard !windows.isEmpty else { throw LimitFailure("Gemini 没有返回额度") }
        return LimitReading(windows: windows, observedAt: now, source: "gemini.google.com")
    }

    /// 窗口形如 [?, 已用比例, 类型, 重置时间]，类型 1 是 5 小时，2 是每周。
    private static func collect(_ value: Any, into found: inout [Int: LimitWindow]) {
        guard let a = value as? [Any] else { return }
        if a.count > 2, let type = (a[2] as? NSNumber)?.doubleValue, type == 1 || type == 2,
           let used = (a[1] as? NSNumber)?.doubleValue, (0...1.5).contains(used) {
            found[Int(type)] = LimitWindow(minutes: type == 1 ? 300 : 10080, usedPercent: min(used * 100, 100),
                                           resetsAt: a.count > 3 ? date(a[3]) : nil)
        }
        for child in a { collect(child, into: &found) }
    }

    private static func date(_ value: Any) -> Date? {
        guard let a = value as? [Any] else { return nil }
        if let s = (a.first as? NSNumber)?.doubleValue, (1_500_000_000...2_200_000_000).contains(s) {
            return Date(timeIntervalSince1970: s)
        }
        return a.lazy.compactMap(date).first
    }
}

/// 查询 gemini.google.com/usage 的两步请求。怎么发由调用方决定：应用内登录窗口，或 Chrome 的登录。
public enum GeminiWebUsage {
    public struct NotSignedIn: Error { public init() {} }
    public struct Response: Sendable {
        public var status: Int, text: String, path: String
        public init(status: Int, text: String, path: String) { self.status = status; self.text = text; self.path = path }
    }
    /// 路径、请求头、表单内容（nil 表示 GET）。
    public typealias Send = (_ path: String, _ headers: [String: String], _ form: String?) async throws -> Response

    /// 应用内登录窗口只允许这些主机。Google 登录会经过 accounts.youtube.com 和当地域名（如 accounts.google.ca）写入会话。
    public static func isGoogle(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let h = url.host?.lowercased() else { return false }
        return h == "google.com" || h.hasSuffix(".google.com") || h == "accounts.youtube.com"
            || h.range(of: #"^accounts\.google\.((com?)\.)?[a-z]{2}$"#, options: .regularExpression) != nil
    }

    public static func read(now: Date = Date(), send: Send) async throws -> LimitReading {
        let page = try await send("/usage", [:], nil)
        // 没登录时会跳到 /app 或登录页。
        guard page.path.hasSuffix("/usage"), page.status != 401, page.status != 403 else { throw NotSignedIn() }
        guard page.status == 200 else { throw LimitFailure("Gemini 用量页返回错误 \(page.status)") }
        var url = URLComponents(string: "/_/BardChatUi/data/batchexecute")!
        var query = [URLQueryItem(name: "rpcids", value: "jSf9Qc"), URLQueryItem(name: "source-path", value: "/usage"),
                     URLQueryItem(name: "hl", value: "en"), URLQueryItem(name: "rt", value: "c")]
        if let v = match(#""cfb2h"\s*:\s*"([^"]+)""#, page.text) { query.append(URLQueryItem(name: "bl", value: v)) }
        if let v = match(#""FdrFJe"\s*:\s*"(-?\d+)""#, page.text) { query.append(URLQueryItem(name: "f.sid", value: v)) }
        url.queryItems = query
        let headers = ["Content-Type": "application/x-www-form-urlencoded;charset=UTF-8", "X-Same-Domain": "1"]
        var r = try await send(url.string!, headers, form(token: match(#""SNlM0e"\s*:\s*"([^"]+)""#, page.text)))
        // 页面里常常没有 at 令牌；不带它时返回 400，并在错误里给出一个可用的。
        if r.status == 400, let token = match(#"\["xsrf","([^"]+)""#, r.text) { r = try await send(url.string!, headers, form(token: token)) }
        if r.status == 401 || r.status == 403 { throw NotSignedIn() }
        guard r.status == 200 else { throw LimitFailure("Gemini 额度接口返回错误 \(r.status)") }
        // 没登录时接口也会返回 200，只是没有内容。
        do { return try GeminiUsageParser.parse(Data(r.text.utf8), at: now) }
        catch let e as LimitFailure where e.step == .signIn { throw NotSignedIn() }
    }

    private static func form(token: String?) -> String {
        func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        return "f.req=" + escape(#"[[["jSf9Qc","[]",null,"generic"]]]"#) + (token.map { "&at=" + escape($0) } ?? "")
    }

    private static func match(_ pattern: String, _ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return text[r].replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "\\u003d", with: "=")
    }
}

/// Chrome 的数据能不能读。只列目录名，不打开任何文件。
public enum ChromeAccess: Sendable {
    case allowed, blocked, notInstalled
    public static func folder(home: URL) -> URL { home.appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true) }
    public static func check(home: URL) -> ChromeAccess {
        do { _ = try FileManager.default.contentsOfDirectory(atPath: folder(home: home).path); return .allowed }
        catch { return isBlocked(error) ? .blocked : .notInstalled }
    }
    static func isBlocked(_ error: Error) -> Bool {
        let e = error as NSError
        let posix = (e.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? e.code
        return e.code == NSFileReadNoPermissionError || posix == Int(EPERM) || posix == Int(EACCES)
    }
}

#if canImport(CommonCrypto)
import CommonCrypto

/// 用 Chrome 里已登录的 Google 会话查询 Gemini 额度。只在用户打开开关后运行；
/// cookie 只在内存里使用，只发给 gemini.google.com，不保存也不记录。
actor GeminiLimits {
    private var chromeKey: Data?

    private static let session: URLSession = {
        // 不让 URLSession 保存或替换 cookie，否则跳转到登录页后会一直用错的那份。
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c, delegate: StayOnGemini(), delegateQueue: nil)
    }()

    /// 跳转到别的域名时不跟随，避免把 cookie 带过去。
    private final class StayOnGemini: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.host == "gemini.google.com" ? request : nil)
        }
    }

    private struct Login { var cookies: String; var authorization: String? }

    func read(home: URL, now: Date = Date()) async throws -> LimitReading {
        let root = ChromeAccess.folder(home: home)
        let folders: [URL]
        do { folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) } catch {
            throw ChromeAccess.isBlocked(error) ? LimitFailure(LimitFailure.chromeBlocked, .grantAccess)
                : LimitFailure("没有找到 Chrome 的数据，请换一种读取方式", .chooseSource)
        }
        let profiles = folders
            .flatMap { [$0.appendingPathComponent("Cookies"), $0.appendingPathComponent("Network/Cookies")] }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { ($0.path.contains("/Default/") ? 0 : 1, $0.path) < ($1.path.contains("/Default/") ? 0 : 1, $1.path) }
        guard !profiles.isEmpty else { throw LimitFailure("请先在 Chrome 里登录 gemini.google.com", .signIn) }
        let key = try chromeKey ?? Self.readChromeKey()
        chromeKey = key
        for db in profiles {
            guard let login = try Self.login(db, key: key, now: now) else { continue }
            do { return try await Self.fetch(login, now) } catch is GeminiWebUsage.NotSignedIn { continue }
        }
        throw LimitFailure("请先在 Chrome 里登录 gemini.google.com", .signIn)
    }

    // MARK: 请求

    private static func fetch(_ login: Login, _ now: Date) async throws -> LimitReading {
        let common = ["Cookie": login.cookies, "Authorization": login.authorization ?? "",
                      "Referer": "https://gemini.google.com/usage", "Accept-Language": "en-US,en;q=0.9",
                      "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36"]
            .filter { !$0.value.isEmpty }
        // 没有这几个头，Google 会把请求当成登录检查并跳走。
        let navigation = ["Accept": "text/html,*/*;q=0.8", "Sec-Fetch-Dest": "document", "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Site": "none", "Sec-Fetch-User": "?1"]
        return try await GeminiWebUsage.read(now: now) { path, headers, form in
            var r = URLRequest(url: URL(string: "https://gemini.google.com" + path)!)
            for (k, v) in common { r.setValue(v, forHTTPHeaderField: k) }
            for (k, v) in form == nil ? navigation : headers.merging(["Accept": "*/*", "Origin": "https://gemini.google.com"], uniquingKeysWith: { $1 }) { r.setValue(v, forHTTPHeaderField: k) }
            if let form { r.httpMethod = "POST"; r.httpBody = Data(form.utf8) }
            let (d, resp) = try await session.data(for: r)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (300..<400).contains(status) { throw GeminiWebUsage.NotSignedIn() }
            return .init(status: status, text: String(decoding: d, as: UTF8.self), path: resp.url?.path ?? "")
        }
    }

    // MARK: Chrome

    private static func run(_ path: String, _ args: [String]) -> Data? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? d : nil
    }

    /// 系统会弹出钥匙串授权，由用户决定是否允许。
    private static func readChromeKey() throws -> Data {
        guard let d = run("/usr/bin/security", ["find-generic-password", "-s", "Chrome Safe Storage", "-w"]) else {
            throw LimitFailure("没有得到「Chrome Safe Storage」的授权。点重试，在系统弹窗里选「始终允许」")
        }
        let secret = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        let salt = Array("saltysalt".utf8)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret, secret.utf8.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
        guard status == kCCSuccess else { throw LimitFailure("无法读取 Chrome 的登录状态") }
        return Data(key)
    }

    private static let names = ["SID", "HSID", "SSID", "APISID", "SAPISID", "__Secure-1PSID", "__Secure-3PSID", "__Secure-1PAPISID",
                                "__Secure-3PAPISID", "__Secure-1PSIDTS", "__Secure-3PSIDTS", "__Secure-1PSIDCC", "__Secure-3PSIDCC",
                                "NID", "OSID", "__Secure-OSID", "COMPASS"]

    private static func login(_ db: URL, key: Data, now: Date) throws -> Login? {
        // immutable=1：不加锁，也不用把 cookie 数据库复制到临时目录。
        var uri = URLComponents(); uri.scheme = "file"; uri.path = db.path; uri.query = "immutable=1"
        let list = names.map { "'\($0)'" }.joined(separator: ",")
        let sql = "SELECT host_key, name, value, hex(encrypted_value) FROM cookies WHERE host_key IN ('.google.com','gemini.google.com') AND name IN (\(list)) ORDER BY host_key;"
        guard let out = run("/usr/bin/sqlite3", ["-readonly", "-separator", "\t", uri.string ?? db.path, sql]) else {
            throw LimitFailure("无法读取 Chrome 的登录状态")
        }
        var jar: [String: String] = [:]
        for line in String(decoding: out, as: UTF8.self).split(separator: "\n") {
            let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard c.count == 4 else { continue }
            if let v = c[2].isEmpty ? decrypt(hex: c[3], host: c[0], key: key) : c[2], !v.isEmpty { jar[c[1]] = v }
        }
        guard jar["__Secure-1PSID"] != nil || jar["__Secure-3PSID"] != nil else { return nil }
        let sapisid = jar["SAPISID"] ?? jar["__Secure-1PAPISID"] ?? jar["__Secure-3PAPISID"]
        let auth = sapisid.map { id -> String in
            let t = Int(now.timeIntervalSince1970), input = Array("\(t) \(id) https://gemini.google.com".utf8)
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
            _ = CC_SHA1(input, CC_LONG(input.count), &digest)
            return "SAPISIDHASH \(t)_" + digest.map { String(format: "%02x", $0) }.joined()
        }
        return Login(cookies: names.compactMap { n in jar[n].map { "\(n)=\($0)" } }.joined(separator: "; "), authorization: auth)
    }

    private static func decrypt(hex: String, host: String, key: Data) -> String? {
        let digits = Array(hex.utf8)
        guard digits.count > 6, digits.count % 2 == 0 else { return nil }
        var bytes = stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(decoding: digits[$0..<($0 + 2)], as: UTF8.self), radix: 16) }
        if bytes.starts(with: Array("v10".utf8)) { bytes.removeFirst(3) }
        var out = [UInt8](repeating: 0, count: bytes.count + kCCBlockSizeAES128), n = 0
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        guard CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), Array(key), key.count,
                      iv, bytes, bytes.count, &out, out.count, &n) == kCCSuccess else { return nil }
        out.removeSubrange(n...)
        // 新版 Chrome 会在明文前加上域名的 SHA-256。
        let h = Array(host.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        _ = CC_SHA256(h, CC_LONG(h.count), &digest)
        if out.starts(with: digest) { out.removeFirst(digest.count) }
        return String(bytes: out, encoding: .utf8)
    }
}
#endif
