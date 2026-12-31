import Foundation

/// 运行官方 Claude Code 的 `/usage` 命令取得额度。登录由 Claude Code 自己处理，这个命令不调用模型，不消耗额度。
public enum ClaudeCLI {
    struct SignedOut: Error {}

    public static func findBinary(home: URL) -> URL? {
        let fm = FileManager.default
        var list = [home.path + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", home.path + "/.npm-global/bin/claude"]
        // Claude 桌面版自带的 Claude Code，按版本号取最新。
        let bundled = home.path + "/Library/Application Support/Claude/claude-code"
        let versions = ((try? fm.contentsOfDirectory(atPath: bundled)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        for version in versions {
            // 新版桌面 app 在版本号下面多了一层校验值目录：2.1.358/2e91923ba1d1/claude.app。
            let root = "\(bundled)/\(version)"
            let nested = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted().map { "\(root)/\($0)" }
            list += ([root] + nested).flatMap { ["\($0)/claude.app/Contents/MacOS/claude", "\($0)/claude"] }
        }
        return list.first { fm.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    static func readLimits(binary: URL) throws -> LimitReading {
        let data = try run(binary, ["-p", "/usage", "--output-format", "json", "--no-session-persistence"], timeout: 40)
        let text = Parse.object(data)?["result"] as? String
        if let reading = text.flatMap({ parse($0, at: Date()) }) { return reading }
        // 没登录时命令也会成功，只是没有额度，所以要另外问一次登录状态。
        if isSignedIn(binary: binary) == false { throw SignedOut() }
        throw LimitFailure(text == nil ? "Claude Code 没有返回额度，稍后自动重试" : "Claude Code 已登录，但没有返回可识别的订阅额度")
    }

    /// nil 表示没有得到答案。只取是否登录，不读账号信息。
    public static func isSignedIn(binary: URL) -> Bool? {
        guard let data = try? run(binary, ["auth", "status"], timeout: 15) else { return nil }
        return Parse.object(data)?["loggedIn"] as? Bool
    }

    /// 在终端里运行官方登录命令的脚本。登录由 Claude Code 和浏览器完成，我们不接触。
    public static func loginScript(binary: URL) -> String {
        TerminalScript.make(binary, ["auth", "login"], intro: "正在打开 Claude 官方登录，请在浏览器里完成。")
    }

    private static func run(_ binary: URL, _ arguments: [String], timeout: TimeInterval) throws -> Data {
        let p = Process(), out = Pipe()
        p.executableURL = binary
        p.arguments = arguments
        // 空目录里没有项目设置，不会触发项目的 hook 或 MCP。
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("token-monitor-empty", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        p.currentDirectoryURL = dir
        // 从 Claude Code 里启动 app 时会带上那个会话的变量，去掉后才是用户自己的登录状态。
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC") }
        env["PATH"] = [binary.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        p.environment = env
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run()
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return data
    }

    /// 形如 `Current session: 23% used · resets Dec 27, 5:11am (Asia/Shanghai)`。
    static func parse(_ text: String, at now: Date) -> LimitReading? {
        let windows = [("Current session", 300), ("Current week (all models)", 10080)].compactMap { title, minutes -> LimitWindow? in
            guard let line = text.split(separator: "\n").first(where: { $0.contains(title) }).map(String.init),
                  let used = line.range(of: #"[0-9.]+(?=% used)"#, options: .regularExpression).flatMap({ Double(line[$0]) }) else { return nil }
            let reset = line.range(of: "resets ").flatMap { resetDate(String(line[$0.upperBound...]), now: now) }
            return LimitWindow(minutes: minutes, usedPercent: used, resetsAt: reset)
        }
        return windows.isEmpty ? nil : LimitReading(windows: windows, observedAt: now, source: "Claude Code")
    }

    static func resetDate(_ raw: String, now: Date) -> Date? {
        var s = raw.trimmingCharacters(in: .whitespaces), zone = TimeZone.current
        if let open = s.lastIndex(of: "("), let close = s.lastIndex(of: ")"), open < close {
            if let z = TimeZone(identifier: String(s[s.index(after: open)..<close])) { zone = z }
            s = s[..<open].trimmingCharacters(in: .whitespaces)
        }
        s = s.replacingOccurrences(of: " at ", with: ", ")
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.calendar = calendar
        // 没有年份或日期时，取现在之后最近的一次。
        for (format, step) in [("MMM d, h:mma", Calendar.Component.year), ("MMM d, ha", .year), ("h:mma", .day), ("ha", .day)] {
            f.dateFormat = format
            guard let d = f.date(from: s) else { continue }
            let units: Set<Calendar.Component> = step == .year ? [.month, .day, .hour, .minute] : [.hour, .minute]
            return calendar.nextDate(after: now.addingTimeInterval(-60), matching: calendar.dateComponents(units, from: d), matchingPolicy: .nextTime)
        }
        return nil
    }
}
