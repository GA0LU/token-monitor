import Foundation

/// 通过 Codex 自带的 app-server 查询额度。登录由 Codex 自己处理，我们不读取它的令牌。
public struct CodexAppServer {
    enum Failure: LocalizedError {
        case message(String), signedOut
        var errorDescription: String? { if case .message(let m) = self { return m }; return "还差一步：登录 Codex" }
    }

    public static func loginScript(binary: URL) -> String {
        TerminalScript.make(binary, ["login"], intro: "正在打开 Codex 官方登录，请在浏览器里完成。")
    }

    public static func findBinary(home: URL) -> URL? {
        let fm = FileManager.default
        var candidates = [
            "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            // Codex 桌面版并入 ChatGPT.app 后，命令行程序放在这里。
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            home.path + "/.local/bin/codex", home.path + "/.npm-global/bin/codex",
        ]
        let nvm = home.path + "/.nvm/versions/node"
        for v in ((try? fm.contentsOfDirectory(atPath: nvm)) ?? []).sorted(by: >) { candidates.append("\(nvm)/\(v)/bin/codex") }
        return candidates.first { fm.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    public static func readLimits(binary: URL, timeout: TimeInterval = 15) throws -> LimitReading {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = binary
        process.arguments = ["app-server"]
        // npm 安装的 codex 是 node 脚本；从 Finder 启动的 app 没有终端里的 PATH。
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = [binary.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"]
            .joined(separator: ":")
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        // 到时终止子进程，读取端会收到 EOF，不会一直卡住。
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
        defer {
            killer.cancel()
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }

        func send(_ object: JSON) throws {
            var data = try JSONSerialization.data(withJSONObject: object)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        try send(["id": 1, "method": "initialize",
                  "params": ["clientInfo": ["name": "token_monitor", "title": "Token Monitor", "version": "0.1.0"]]])

        var buffer = Data()
        while true {
            let data = output.fileHandleForReading.availableData
            if data.isEmpty { throw Failure.message("Codex 没有在 \(Int(timeout)) 秒内返回额度") }
            buffer.append(data)
            while let nl = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<nl])
                buffer = Data(buffer[(nl + 1)...])
                guard let o = Parse.object(line), o["method"] == nil, let id = (o["id"] as? NSNumber)?.intValue else { continue }
                if let e = (o["error"] as? JSON)?["message"] as? String, e.lowercased().contains("authentication required") { throw Failure.signedOut }
                if let e = o["error"] as? JSON { throw Failure.message("Codex：\(e["message"] as? String ?? "未知错误")") }
                if id == 1 {
                    try send(["method": "initialized"])
                    try send(["id": 2, "method": "account/rateLimits/read"])
                } else if id == 2 {
                    guard let r = o["result"] as? JSON, let reading = parse(r, at: Date()) else {
                        throw Failure.message("Codex 返回的额度格式无法识别")
                    }
                    return reading
                }
            }
        }
    }

    static func parse(_ result: JSON, at date: Date) -> LimitReading? {
        guard let s = (result["rateLimitsByLimitId"] as? JSON)?["codex"] as? JSON ?? result["rateLimits"] as? JSON else { return nil }
        let windows = ["primary", "secondary"].compactMap { name -> LimitWindow? in
            guard let w = s[name] as? JSON, let used = Parse.double(w["usedPercent"]) else { return nil }
            return LimitWindow(minutes: Parse.int(w["windowDurationMins"]), usedPercent: used, resetsAt: Parse.date(w["resetsAt"]))
        }
        return windows.isEmpty ? nil : LimitReading(windows: windows, observedAt: date, source: "Codex 实时查询")
    }
}
