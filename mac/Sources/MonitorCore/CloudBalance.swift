import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit

enum CloudSigner {
    static func hmac(_ key: Data, _ text: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key))) }
    static func stamp(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = format
        return f.string(from: date)
    }

    /// 腾讯云 V3 签名（TC3-HMAC-SHA256）。
    static func tencent(host: String, service: String, action: String, version: String, body: String, keyID: String, secret: String, date: Date) -> URLRequest {
        let type = "application/json; charset=utf-8", signed = "content-type;host;x-tc-action"
        let day = stamp(date, "yyyy-MM-dd"), time = "\(Int(date.timeIntervalSince1970))", scope = "\(day)/\(service)/tc3_request"
        let canonical = ["POST", "/", "", "content-type:\(type)\nhost:\(host)\nx-tc-action:\(action.lowercased())\n", signed, AliyunSigner.sha256(body)].joined(separator: "\n")
        let text = ["TC3-HMAC-SHA256", time, scope, AliyunSigner.sha256(canonical)].joined(separator: "\n")
        let key = hmac(hmac(hmac(Data("TC3\(secret)".utf8), day), service), "tc3_request")
        var r = URLRequest(url: URL(string: "https://\(host)/")!)
        r.httpMethod = "POST"; r.httpBody = Data(body.utf8)
        for (k, v) in ["Content-Type": type, "X-TC-Action": action, "X-TC-Version": version, "X-TC-Timestamp": time,
                       "Authorization": "TC3-HMAC-SHA256 Credential=\(keyID)/\(scope), SignedHeaders=\(signed), Signature=\(AliyunSigner.hex(hmac(key, text)))"] { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    /// 火山引擎签名（HMAC-SHA256），步骤和官方示例 volc-openapi-demos 一致。
    static func volcengine(host: String, service: String, region: String, query: [String: String], body: String, type: String, keyID: String, secret: String, date: Date) -> URLRequest {
        let time = stamp(date, "yyyyMMdd'T'HHmmss'Z'"), day = String(time.prefix(8)), hash = AliyunSigner.sha256(body)
        let signed = "content-type;host;x-content-sha256;x-date", scope = "\(day)/\(region)/\(service)/request"
        let q = query.sorted { $0.key < $1.key }.map { "\(AliyunSigner.encode($0.key))=\(AliyunSigner.encode($0.value))" }.joined(separator: "&")
        let canonical = ["POST", "/", q, "content-type:\(type)\nhost:\(host)\nx-content-sha256:\(hash)\nx-date:\(time)\n", signed, hash].joined(separator: "\n")
        let text = ["HMAC-SHA256", time, scope, AliyunSigner.sha256(canonical)].joined(separator: "\n")
        let key = hmac(hmac(hmac(hmac(Data(secret.utf8), day), region), service), "request")
        var r = URLRequest(url: URL(string: "https://\(host)/?\(q)")!)
        r.httpMethod = "POST"; r.httpBody = Data(body.utf8)
        for (k, v) in ["Content-Type": type, "X-Date": time, "X-Content-Sha256": hash,
                       "Authorization": "HMAC-SHA256 Credential=\(keyID)/\(scope), SignedHeaders=\(signed), Signature=\(AliyunSigner.hex(hmac(key, text)))"] { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }
}
#endif

extension BalanceClient {
    static func keyID(_ s: ProviderSecret) throws -> String {
        guard let id = s.keyID, !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ".") }) else {
            throw BalanceFailure("请填写 AccessKey ID（腾讯云叫 SecretId）", needsKey: true)
        }
        return id
    }

    func tencent(_ c: ProviderConfig, _ secret: ProviderSecret, _ now: Date) async throws -> BalanceReading {
        #if canImport(CryptoKit)
        let r = CloudSigner.tencent(host: c.host!, service: "billing", action: "DescribeAccountBalance", version: "2018-07-09", body: "{}",
                                    keyID: try Self.keyID(secret), secret: secret.key, date: now)
        guard let o = try await send(r, hint: nil) as? JSON else { throw Self.missing }
        return try Self.tencent(o, c.region, now)
        #else
        throw BalanceFailure("这个系统暂不支持腾讯云")
        #endif
    }

    static func tencent(_ o: JSON, _ region: ProviderRegion, _ now: Date) throws -> BalanceReading {
        guard let r = o["Response"] as? JSON else { throw missing }
        if let e = r["Error"] as? JSON {
            // 错误说明里可能带密钥编号，所以只看错误代码。
            let code = e["Code"] as? String ?? ""
            if code.hasPrefix("AuthFailure.SignatureExpire") { throw BalanceFailure("这台电脑的时间不准，腾讯云拒绝了请求") }
            if code.hasPrefix("AuthFailure.SignatureFailure") { throw BalanceFailure("SecretKey 不正确", needsKey: true) }
            if code.contains("UnauthorizedOperation") { throw BalanceFailure("这个密钥没有查看余额的权限，请给子账号加上账单只读权限", needsKey: true) }
            if code.hasPrefix("AuthFailure") { throw BalanceFailure("SecretId 不存在或已停用，请检查密钥和站点", needsKey: true) }
            if code.contains("LimitExceeded") { throw BalanceFailure("请求太频繁，稍后自动重试") }
            throw BalanceFailure("腾讯云没有返回余额")
        }
        return one(Money(currency: region == .china ? "CNY" : "USD", remaining: try need(r["RealBalance"]) / 100), now)
    }

    func volcengine(_ c: ProviderConfig, _ secret: ProviderSecret, _ now: Date) async throws -> BalanceReading {
        #if canImport(CryptoKit)
        let r = CloudSigner.volcengine(host: c.host!, service: "billing", region: "cn-beijing", query: ["Action": "QueryBalanceAcct", "Version": "2022-01-01"],
                                       body: "{}", type: "application/json", keyID: try Self.keyID(secret), secret: secret.key, date: now)
        // 出错时 HTTP 状态是 4xx，原因在返回内容里。
        let (data, status) = try await load(r)
        return try Self.volcengine(data, status, now)
        #else
        throw BalanceFailure("这个系统暂不支持火山引擎")
        #endif
    }

    static func volcengine(_ data: Data, _ status: Int, _ now: Date) throws -> BalanceReading {
        let o = Parse.object(data)
        if status != 200 || (o?["ResponseMetadata"] as? JSON)?["Error"] != nil {
            let code = ((o?["ResponseMetadata"] as? JSON)?["Error"] as? JSON)?["Code"] as? String ?? ""
            if code.contains("SignatureDoesNotMatch") { throw BalanceFailure("Secret Access Key 不正确", needsKey: true) }
            if code.contains("AccessDenied") || code.contains("Forbidden") { throw BalanceFailure("这个密钥没有查看余额的权限，请给子用户加上账单只读权限", needsKey: true) }
            if code.contains("InvalidAccessKey") || code.contains("InvalidCredential") { throw BalanceFailure("Access Key ID 不存在或已停用", needsKey: true) }
            if code.contains("Expired") || code.contains("InvalidTimestamp") { throw BalanceFailure("这台电脑的时间不准，火山引擎拒绝了请求") }
            throw httpFailure(status) ?? BalanceFailure("火山引擎没有返回余额")
        }
        guard let r = o?["Result"] as? JSON else { throw missing }
        let currency = r["Currency"] as? String ?? ""
        return one(Money(currency: currency.isEmpty ? "CNY" : currency, remaining: try need(r["AvailableBalance"])), now)
    }
}
