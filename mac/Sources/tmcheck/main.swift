import Foundation
import MonitorCore

// 在终端核对读数用。只输出汇总数字和状态，不输出对话内容，也不读钥匙串。
signal(SIGPIPE, SIG_IGN)
let start = Date()
let engine = UsageEngine()
await engine.setGemini(.antigravity)
await engine.refreshLimits()
let snapshot = await engine.snapshot()
for v in snapshot.vendors {
    print("\n== \(v.vendor.name) ==")
    if let l = v.limits {
        for w in l.windows {
            let reset = w.resetsAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "未知"
            print("  \(w.label)额度：" + (w.isExpired(at: Date()) ? "已重置，等待新数据" : String(format: "剩余 %.1f%%", w.remainingPercent)) + "，重置时间 \(w.resetIsEstimated == true ? "约 " : "")\(reset)")
        }
    }
    print("  今天：\(v.today.map { Format.tokens($0.total) } ?? "无数据")  近 7 天：\(v.last7Days.map { Format.tokens($0.total) } ?? "无数据")")
    for s in v.statuses { print("  [\(s.state.rawValue)] \(s.name)：\(s.message)") }
}
print(String(format: "\n用时 %.1f 秒", Date().timeIntervalSince(start)))
