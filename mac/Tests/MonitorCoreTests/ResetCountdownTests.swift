import XCTest
@testable import MonitorCore

final class ResetCountdownTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_400_000)
    private func window(_ minutes: Int, _ left: TimeInterval?, used: Double = 10, estimated: Bool? = nil) -> LimitWindow {
        LimitWindow(minutes: minutes, usedPercent: used, resetsAt: left.map { now.addingTimeInterval($0) }, resetIsEstimated: estimated)
    }

    func testFraction() {
        XCTAssertEqual(window(300, 9000).timeFraction(at: now)!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(window(300, 18_000).timeFraction(at: now), 1)
        XCTAssertEqual(window(300, 18_030).timeFraction(at: now), 1) // 两边时钟差一点也不超过满格
        XCTAssertNil(window(300, 0).timeFraction(at: now)) // 已重置不能是满格
        XCTAssertNil(window(300, -60).timeFraction(at: now))
        XCTAssertNil(window(300, nil).timeFraction(at: now))
        XCTAssertNil(window(0, 100).timeFraction(at: now))
    }

    func testSegments() {
        XCTAssertEqual([300, 10080, 43200, 1440, 90, 0].map { window($0, 60).timeSegments }, [5, 7, 1, 1, 1, 1])
        let w = window(300, 9000)
        XCTAssertEqual((0..<5).map { w.segmentFill($0, at: now) }, [1, 1, 0.5, 0, 0])
        XCTAssertEqual((0..<5).map { window(300, -1).segmentFill($0, at: now) }, [0, 0, 0, 0, 0])
    }

    func testText() {
        let day = 86_400.0
        for (left, text) in [(3 * day + 6 * 3600, "3 天 6 小时后重置"), (2 * day, "2 天后重置"), (day - 60, "23 小时 59 分后重置"), (2 * 3600 + 14 * 60, "2 小时 14 分后重置"),
                             (3600, "1 小时后重置"), (3541, "1 小时后重置"), (3540, "59 分钟后重置"), (61, "2 分钟后重置"), (1, "1 分钟后重置"), (0, "等待新数据"), (-9, "等待新数据")] {
            XCTAssertEqual(window(10080, left).countdownText(at: now), text)
        }
        XCTAssertEqual(window(10080, day, estimated: true).countdownText(at: now), "约 1 天后重置")
        XCTAssertEqual(window(300, nil, used: 0).countdownText(at: now), "尚未开始计时")
        XCTAssertEqual(window(300, nil, used: 5).countdownText(at: now), "重置时间未知")
    }

    func testSchedule() {
        let reset = now.addingTimeInterval(1234), stale = now.addingTimeInterval(2701)
        let d = WidgetSchedule.dates(resets: [reset, reset, now.addingTimeInterval(-5), now.addingTimeInterval(600_000)], staleAt: stale, now: now)
        XCTAssertEqual(d.first, now); XCTAssertEqual(d, Array(Set(d)).sorted())
        XCTAssertTrue(d.contains(reset) && d.contains(stale) && d.contains(now.addingTimeInterval(600_000)))
        XCTAssertLessThan(d.count, 60)
        // 前半小时里，任何时刻显示的条目最多晚一分钟，倒计时每条都在变。
        let hour = d.filter { $0 <= now.addingTimeInterval(1800) }
        XCTAssertTrue(zip(hour, hour.dropFirst()).allSatisfy { $1.timeIntervalSince($0) <= 60 })
        let w = LimitWindow(minutes: 300, usedPercent: 10, resetsAt: reset)
        XCTAssertEqual(d.first { w.isExpired(at: $0) }, reset) // 到点那一条就换成等待新数据
        XCTAssertEqual(Set(hour.filter { $0 < reset }.map { w.countdownText(at: $0) }).count, 21)
        XCTAssertEqual(WidgetSchedule.dates(resets: [], staleAt: nil, now: now).count, 46)
    }
}
