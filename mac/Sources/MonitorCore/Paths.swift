import Foundation

public struct Paths: Sendable {
    public var home: URL
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    /// app 写、小组件只读。小组件在沙盒里，用只读例外权限访问这个目录。
    public var support: URL { home.appendingPathComponent("Library/Application Support/TokenMonitor", isDirectory: true) }
    public var snapshot: URL { support.appendingPathComponent("snapshot.json") }
    /// 自定义服务商的设置，不含密钥。
    public var providers: URL { support.appendingPathComponent("providers.json") }
    public var spend: URL { support.appendingPathComponent("spend.json") }
    public var claudeCapture: URL { support.appendingPathComponent("claude-statusline.json") }
    public var claudeLimits: URL { support.appendingPathComponent("claude-limits.json") }

    /// app 从本机已安装的应用取图标存到这里，小组件在沙盒里只能读这个目录。
    public func icon(_ v: Vendor) -> URL { support.appendingPathComponent("icon-\(v.rawValue).png") }

    public func ensureSupport() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    /// 沙盒进程里 homeDirectory 是容器目录，要从用户数据库取真实主目录。
    public static func realHome() -> URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }
}

public enum SnapshotStore {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }
    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }
    public static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try encoder().encode(value).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder().decode(type, from: data)
    }
}
