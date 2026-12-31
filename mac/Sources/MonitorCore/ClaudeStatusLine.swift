import Foundation

/// Claude 的 5 小时 / 7 天额度通过 Claude Code 官方 statusLine 功能取得：
/// Claude Code 把会话信息（含 rate_limits）交给我们的脚本，脚本存到本机。不读取登录令牌。
public struct ClaudeStatusLine {
    public enum Failure: LocalizedError {
        case unreadableSettings
        public var errorDescription: String? { "~/.claude/settings.json 不是有效的 JSON，没有改动它。请先修好这个文件。" }
    }

    let paths: Paths
    public init(paths: Paths = Paths()) { self.paths = paths }

    // 跟随符号链接，否则原子写入会把 dotfiles 链接换成普通文件。
    var settings: URL { paths.home.appendingPathComponent(".claude/settings.json").resolvingSymlinksInPath() }
    var script: URL { paths.support.appendingPathComponent("claude-statusline.sh") }
    var previous: URL { paths.support.appendingPathComponent("claude-statusline-previous.json") }
    var command: String { "/bin/sh '\(script.path.replacingOccurrences(of: "'", with: "'\\''"))'" }

    public var isInstalled: Bool {
        guard let s = try? readSettings() else { return false }
        return (s["statusLine"] as? JSON)?["command"] as? String == command
    }

    private func readSettings() throws -> JSON {
        guard FileManager.default.fileExists(atPath: settings.path) else { return [:] }
        guard let o = Parse.object(try Data(contentsOf: settings)) else { throw Failure.unreadableSettings }
        return o
    }

    private func writeSettings(_ s: JSON) throws {
        let data = try JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: settings, options: .atomic)
    }

    public func install() throws {
        var s = try readSettings()
        if (s["statusLine"] as? JSON)?["command"] as? String == command { return }
        let fm = FileManager.default
        try paths.ensureSupport()
        try fm.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: settings.path) {
            let backup = paths.support.appendingPathComponent("claude-settings-backup.json")
            try? fm.removeItem(at: backup)
            try fm.copyItem(at: settings, to: backup)
        }

        var line = s["statusLine"] as? JSON ?? ["type": "command"]
        let chained = line["command"] as? String
        try? fm.removeItem(at: previous)
        if let old = s["statusLine"] {
            try JSONSerialization.data(withJSONObject: ["statusLine": old]).write(to: previous, options: .atomic)
        }
        try Self.scriptText(capture: paths.claudeCapture.path, chained: chained)
            .write(to: script, atomically: true, encoding: .utf8)
        line["type"] = "command"
        line["command"] = command
        s["statusLine"] = line
        try writeSettings(s)
    }

    public func uninstall() throws {
        var s = try readSettings()
        // 用户后来自己换了状态栏，就不动它。
        guard (s["statusLine"] as? JSON)?["command"] as? String == command else { return }
        let old = (try? Data(contentsOf: previous)).flatMap(Parse.object)?["statusLine"]
        s["statusLine"] = old
        try writeSettings(s)
        for url in [script, previous, paths.claudeCapture] { try? FileManager.default.removeItem(at: url) }
    }

    static func scriptText(capture: String, chained: String?) -> String {
        func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var text = """
        #!/bin/sh
        # 由 Token Monitor 生成：保存 Claude Code 提供的额度信息。
        umask 077
        input=$(cat)
        out=\(quote(capture))
        case "$input" in
          *'"rate_limits"'*) printf '%s' "$input" > "$out.$$" && mv -f "$out.$$" "$out" ;;
        esac

        """
        if let chained { text += "printf '%s' \"$input\" | /bin/sh -c \(quote(chained))\n" }
        return text
    }

    // MARK: 读取

    static func parse(_ data: Data, observedAt: Date) -> LimitReading? {
        guard let limits = Parse.object(data)?["rate_limits"] as? JSON else { return nil }
        let windows = [("five_hour", 300), ("seven_day", 10080)].compactMap { key, minutes -> LimitWindow? in
            guard let w = limits[key] as? JSON, let used = Parse.double(w["used_percentage"]) else { return nil }
            return LimitWindow(minutes: minutes, usedPercent: used, resetsAt: Parse.date(w["resets_at"]))
        }
        return windows.isEmpty ? nil : LimitReading(windows: windows, observedAt: observedAt, source: "Claude Code 状态栏")
    }

    /// 多个会话会轮流上报，闲置会话报的是旧数。同一窗口内用量只增不减，所以取较大值；重置时间更晚的窗口优先。
    static func merge(old: LimitReading?, new: LimitReading) -> LimitReading {
        guard let old else { return new }
        var result = new
        for o in old.windows {
            guard let i = result.windows.firstIndex(where: { $0.minutes == o.minutes }) else {
                result.windows.append(o); continue
            }
            let n = result.windows[i]
            guard let oldReset = o.resetsAt, let newReset = n.resetsAt else { continue }
            let gap = oldReset.timeIntervalSince(newReset)
            if gap > 120 || (abs(gap) <= 120 && o.usedPercent > n.usedPercent) { result.windows[i] = o }
        }
        result.windows.sort { $0.minutes < $1.minutes }
        return result
    }

    func currentLimits() -> LimitReading? {
        let stored = SnapshotStore.read(LimitReading.self, from: paths.claudeLimits)
        guard let data = try? Data(contentsOf: paths.claudeCapture),
              let modified = (try? FileManager.default.attributesOfItem(atPath: paths.claudeCapture.path))?[.modificationDate] as? Date,
              let new = Self.parse(data, observedAt: modified) else { return stored }
        let merged = Self.merge(old: stored, new: new)
        if merged != stored { try? SnapshotStore.write(merged, to: paths.claudeLimits) }
        return merged
    }
}
