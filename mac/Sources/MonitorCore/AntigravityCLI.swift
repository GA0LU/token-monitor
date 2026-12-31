import Foundation

/// 运行 Google 官方 Antigravity 命令行工具的 `agy usage --json`。登录由它自己处理，查询不调用模型，不消耗额度。
/// 不去连 Antigravity 桌面版的本机服务：新版特意不再公开那个服务的访问口令。
public enum AntigravityCLI {
    public static let installPage = URL(string: "https://antigravity.google/docs/getting-started")!

    public static func findBinary(home: URL) -> URL? {
        [home.path + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    public static func loginScript(binary: URL) -> String {
        TerminalScript.make(binary, ["login"], intro: "正在打开 Antigravity 官方登录，请按提示登录 Google。")
    }

    public static func isReady(home: URL) -> Bool { (try? readLimits(home: home)) != nil }

    static func readLimits(home: URL, now: Date = Date()) throws -> LimitReading {
        guard let binary = findBinary(home: home) else {
            throw LimitFailure("还差一步：安装 Google 官方的 Antigravity 命令行工具", .install)
        }
        let r = try run(binary, ["--log-file", "/dev/null", "usage", "--json"], timeout: 30)
        // 每次运行默认会在 ~/.gemini 里多留一个日志文件，所以上面把日志丢掉。
        // 不用旧版的 `agy -p /usage`：更早的版本会把它当成提问发给模型。旧版会自动更新。
        if let reading = parse(r.output, at: now) { return reading }
        if signedOut(r) { throw LimitFailure("还差一步：登录 Antigravity 命令行工具", .signIn) }
        throw failure(r.output)
    }

    private static func failure(_ output: Data) -> LimitFailure {
        status(output) == "SUCCESS" ? LimitFailure("Antigravity 没有返回 Gemini 额度", .chooseSource) : LimitFailure("Antigravity 查询额度失败，稍后自动重试")
    }
    private static func status(_ output: Data) -> String? { Parse.object(output)?["status"] as? String }

    struct Output { var output: Data; var error: String }
    static func signedOut(_ r: Output) -> Bool {
        (r.error + ((Parse.object(r.output)?["error"] as? String) ?? "")).lowercased().contains("authentication required")
    }

    /// 只取 Gemini 模型那一组；同一份返回里还有 Claude 和 GPT 一组。
    static func parse(_ data: Data, at now: Date) -> LimitReading? {
        guard let o = Parse.object(data), let command = o["command"] as? JSON, command["name"] as? String == "usage",
              let groups = (command["data"] as? JSON)?["groups"] as? [JSON] else { return nil }
        var found: [Int: LimitWindow] = [:]
        for b in groups.flatMap({ $0["buckets"] as? [JSON] ?? [] }) {
            let minutes: Int
            switch b["id"] as? String { case "gemini-5h": minutes = 300; case "gemini-weekly": minutes = 10080; default: continue }
            guard b["disabled"] as? Bool != true, let left = Parse.double(b["remaining_fraction"]), (0...1).contains(left) else { continue }
            // 还没开始用的窗口，重置时间是 1970 年，等于没有。
            let reset = Parse.date(b["reset_time"]).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
            found[minutes] = LimitWindow(minutes: minutes, usedPercent: (1 - left) * 100, resetsAt: reset)
        }
        return found.isEmpty ? nil : LimitReading(windows: found.values.sorted { $0.minutes < $1.minutes }, observedAt: now, source: "Antigravity")
    }

    private static func run(_ binary: URL, _ arguments: [String], timeout: TimeInterval) throws -> Output {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = binary; p.arguments = arguments
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("token-monitor-empty", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        p.currentDirectoryURL = dir
        // 关掉标准输入：没登录时它会立刻退出，不会等人输入。
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = err
        try p.run()
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
        defer { killer.cancel() }
        let errors = DispatchQueue(label: "agy.stderr"), box = ErrorText()
        errors.async { box.data = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        errors.sync {}
        p.waitUntilExit()
        return Output(output: data, error: String(decoding: box.data, as: UTF8.self))
    }
    private final class ErrorText: @unchecked Sendable { var data = Data() }
}
