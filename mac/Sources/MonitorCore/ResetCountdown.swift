import Foundation

/// 距离重置还有多久。只用已有的重置时间推算，不会多查一次额度。
extension LimitWindow {
    /// 剩余时间占整个窗口的比例：窗口刚开始是 1，越接近重置越小。没有重置时间或已经重置时为 nil，不画条。
    public func timeFraction(at now: Date) -> Double? {
        guard minutes > 0, let r = resetsAt, r > now else { return nil }
        return min(r.timeIntervalSince(now) / (Double(minutes) * 60), 1)
    }

    /// 时间条分几格：5 小时分 5 格，7 天分 7 格。其他长度不分格。
    public var timeSegments: Int {
        if minutes % 1440 == 0, (2...7).contains(minutes / 1440) { return minutes / 1440 }
        if minutes % 60 == 0, (2...7).contains(minutes / 60) { return minutes / 60 }
        return 1
    }

    /// 第 `index` 格填多满。剩余时间靠左，和额度条方向一致。
    public func segmentFill(_ index: Int, at now: Date) -> Double {
        min(max((timeFraction(at: now) ?? 0) * Double(timeSegments) - Double(index), 0), 1)
    }

    public func countdownText(at now: Date) -> String {
        guard let r = resetsAt else { return usedPercent <= 0 ? "尚未开始计时" : "重置时间未知" }
        if r <= now { return "等待新数据" }
        return (resetIsEstimated == true ? "约 " : "") + Self.duration(until: r, now: now) + "后重置"
    }

    /// 向上取整，最后一分钟显示 1 分钟，不会出现 0。
    static func duration(until end: Date, now: Date) -> String {
        let total = Int((end.timeIntervalSince(now) / 60).rounded(.up))
        let days = total / 1440, hours = total % 1440 / 60, left = total % 60
        return days > 0 ? "\(days) 天" + (hours > 0 ? " \(hours) 小时" : "")
            : hours > 0 ? "\(hours) 小时" + (left > 0 ? " \(left) 分" : "") : "\(left) 分钟"
    }
}

/// 小组件预先生成的时刻。系统按时换上，两次载入之间条和文字也会走。
public enum WidgetSchedule {
    public static func dates(resets: [Date], staleAt: Date?, now: Date) -> [Date] {
        // 系统每 15 分钟会来换一批。前 30 分钟每分钟一条，之后到 3 小时每 10 分钟一条，条目少，占用小。
        let minutes = Array(1...30) + Array(stride(from: 40, through: 180, by: 10))
        let ticks = minutes.map { now.addingTimeInterval(Double($0) * 60) }
        // 重置和数据过期的时刻单独加入，到点就换。
        let exact = (resets + [staleAt].compactMap { $0 }).filter { $0 > now }
        return [now] + Set(ticks + exact).sorted()
    }
}
