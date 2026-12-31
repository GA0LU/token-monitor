import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit

/// 阿里云 V3 签名（ACS3-HMAC-SHA256）。
enum AliyunSigner {
    static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
    static func sha256(_ s: String) -> String { hex(SHA256.hash(data: Data(s.utf8))) }

    static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")) ?? ""
    }

    static func request(host: String, action: String, version: String, query: [String: String] = [:], keyID: String, secret: String,
                        nonce: String, date: Date) -> (request: URLRequest, canonicalHash: String) {
        let f = ISO8601DateFormatter(); f.timeZone = TimeZone(identifier: "UTC")
        let body = sha256("")
        let headers = ["host": host, "x-acs-action": action, "x-acs-content-sha256": body, "x-acs-date": f.string(from: date),
                       "x-acs-signature-nonce": nonce, "x-acs-version": version]
        let names = headers.keys.sorted(), signed = names.joined(separator: ";")
        let q = query.sorted { $0.key < $1.key }.map { "\(encode($0.key))=\(encode($0.value))" }.joined(separator: "&")
        let canonical = ["POST", "/", q, names.map { "\($0):\(headers[$0]!)\n" }.joined(), signed, body].joined(separator: "\n")
        let hash = sha256(canonical)
        let mac = HMAC<SHA256>.authenticationCode(for: Data("ACS3-HMAC-SHA256\n\(hash)".utf8), using: SymmetricKey(data: Data(secret.utf8)))
        var r = URLRequest(url: URL(string: "https://\(host)/" + (q.isEmpty ? "" : "?" + q))!)
        r.httpMethod = "POST"
        for n in names where n != "host" { r.setValue(headers[n], forHTTPHeaderField: n) }
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("ACS3-HMAC-SHA256 Credential=\(keyID),SignedHeaders=\(signed),Signature=\(hex(mac))", forHTTPHeaderField: "Authorization")
        return (r, hash)
    }
}
#endif

extension BalanceClient {
    func aliyun(_ c: ProviderConfig, _ secret: ProviderSecret, _ now: Date) async throws -> BalanceReading {
        #if canImport(CryptoKit)
        let r = AliyunSigner.request(host: c.host!, action: "QueryAccountBalance", version: "2017-12-14", keyID: try Self.keyID(secret), secret: secret.key,
                                     nonce: UUID().uuidString, date: now).request
        let (data, status) = try await load(r)
        return try Self.aliyun(data, status, now)
        #else
        throw BalanceFailure("这个系统暂不支持阿里云")
        #endif
    }

    static func aliyun(_ data: Data, _ status: Int, _ now: Date) throws -> BalanceReading {
        let o = Parse.object(data)
        if status != 200 || o?["Success"] as? Bool == false {
            // 错误说明里可能带 AccessKey ID，所以只看错误代码。
            let code = o?["Code"] as? String ?? ""
            if code.hasPrefix("InvalidAccessKeyId") { throw BalanceFailure("AccessKey ID 不存在或已停用", needsKey: true) }
            if code.hasPrefix("SignatureDoesNotMatch") || code.hasPrefix("IncompleteSignature") { throw BalanceFailure("AccessKey Secret 不正确", needsKey: true) }
            if code.contains("NoPermission") || code.contains("NotAuthorized") || code.contains("Forbidden") {
                throw BalanceFailure("这个 AccessKey 没有查看余额的权限，需要 bss:DescribeAcccount", needsKey: true)
            }
            if code.contains("InvalidTimeStamp") { throw BalanceFailure("这台 Mac 的时间不准，阿里云拒绝了请求") }
            if code.contains("Throttling") { throw BalanceFailure("请求太频繁，稍后自动重试") }
            throw httpFailure(status) ?? BalanceFailure("阿里云没有返回余额")
        }
        guard let d = o?["Data"] as? JSON, let left = amount(d["AvailableAmount"]) else { throw BalanceFailure("返回里没有余额") }
        return BalanceReading(amounts: [Money(currency: d["Currency"] as? String ?? "CNY", remaining: left)], observedAt: now)
    }
}
