import AppKit
import MonitorCore
import SwiftUI
import WidgetKit

/// 与系统电池小组件一致的状态色：剩余充足绿色，30% 以下橙色，10% 以下红色。
public func limitColor(remaining: Double) -> Color {
    remaining < 10 ? .red : remaining < 30 ? .orange : .green
}

extension LimitWindow {
    /// 满格表示全部剩余。已重置时没有有效数字，画成空的。
    func fraction(at now: Date) -> Double { isExpired(at: now) ? 0 : remainingPercent / 100 }
    func text(at now: Date) -> String { remainingText(at: now) ?? "–" }
    func number(at now: Date) -> String { isExpired(at: now) ? "–" : "\(Int(remainingPercent.rounded()))%" }
    func textColor(at now: Date) -> Color { !isExpired(at: now) && remainingPercent < 10 ? .red : .primary }
}

extension VendorUsage {
    /// 没有额度时的简短原因，完整说明在主窗口里。
    var emptyText: String {
        switch statuses.first(where: { $0.name == "订阅额度" })?.state {
        case .needsSetup: return vendor == .claude ? "待登录" : "待开启"
        case .error: return "读取失败"
        default: return "没有数据"
        }
    }
}

/// 用本机已安装应用的图标；没有就用系统符号，不自带厂商商标。
public struct VendorIcon: View {
    let vendor: Vendor, size: CGFloat
    public init(_ vendor: Vendor, size: CGFloat) { self.vendor = vendor; self.size = size }

    private var symbol: String {
        switch vendor {
        case .claude: return "asterisk"
        case .openai: return "hexagon"
        case .gemini: return "sparkle"
        case .grok: return "bolt.fill"
        }
    }
    public var body: some View {
        if let image = NSImage(contentsOf: Paths(home: Paths.realHome()).icon(vendor)) {
            picture(Image(nsImage: image).resizable()).scaledToFit().frame(width: size, height: size)
        } else {
            Image(systemName: symbol).font(.system(size: size * 0.7, weight: .semibold)).frame(width: size, height: size)
        }
    }
    @ViewBuilder private func picture(_ image: Image) -> some View {
        // 透明或着色外观下去色，否则会变成一块纯白。
        if #available(macOS 15.0, *) { image.widgetAccentedRenderingMode(.desaturated) } else { image }
    }
}

struct Ring: View {
    let window: LimitWindow?
    let now: Date
    let width: CGFloat
    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.12), lineWidth: width)
            if let w = window, w.fraction(at: now) > 0 {
                Circle().trim(from: 0, to: w.fraction(at: now))
                    .stroke(limitColor(remaining: w.remainingPercent), style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .widgetAccentable()
            }
        }
        .padding(width / 2)
    }
}

/// 外圈是时间较长的窗口（7 天），内圈是较短的（5 小时）。
public struct LimitRings: View {
    let usage: VendorUsage, now: Date, size: CGFloat
    public init(_ usage: VendorUsage, now: Date, size: CGFloat) { self.usage = usage; self.now = now; self.size = size }

    public var body: some View {
        let windows = usage.limits?.windows ?? []
        let width = max(3, size * 0.085)
        ZStack {
            Ring(window: windows.last, now: now, width: width)
            if windows.count > 1 { Ring(window: windows.first, now: now, width: width).padding(width * 1.35) }
            VendorIcon(usage.vendor, size: size * 0.42).opacity(windows.isEmpty ? 0.6 : 1)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(usage.vendor.name)
        .accessibilityValue(windows.isEmpty ? usage.emptyText : windows.map { "\($0.label) \($0.text(at: now))，\($0.countdownText(at: now))" }.joined(separator: "，"))
    }
}

public struct LimitBar: View {
    let window: LimitWindow, now: Date
    public init(_ window: LimitWindow, now: Date) { self.window = window; self.now = now }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(window.text(at: now)).fontWeight(.semibold).fontDesign(.rounded).monospacedDigit().foregroundStyle(window.textColor(at: now))
            }
            .font(.caption)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.12))
                    if window.fraction(at: now) > 0 {
                        Capsule().fill(limitColor(remaining: window.remainingPercent).gradient)
                            .frame(width: max(g.size.height, g.size.width * window.fraction(at: now))).widgetAccentable()
                    }
                }
            }
            .frame(height: 6)
            TimeBar(window: window, now: now).padding(.top, -1)
            Text(window.countdownText(at: now)).font(.caption2).fontDesign(.rounded).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .help(window.resetHelp(at: now))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.label)
        .accessibilityValue("\(window.text(at: now))，\(window.countdownText(at: now))")
        .accessibilityHint(window.resetHelp(at: now))
    }
}

/// 离重置还剩多少时间。用中性色，不和额度的绿、橙、红混淆。
struct TimeBar: View {
    let window: LimitWindow, now: Date
    /// 圆环下面位置小，分格会显得碎，用连续的细条。
    var isSegmented = true
    var body: some View {
        if let fraction = window.timeFraction(at: now) {
            let count = isSegmented ? window.timeSegments : 1
            HStack(spacing: 1.5) {
                ForEach(0..<count, id: \.self) { i in
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.primary.opacity(0.1))
                            Rectangle().fill(.primary.opacity(0.45)).frame(width: g.size.width * (count == 1 ? fraction : window.segmentFill(i, at: now)))
                        }
                    }
                }
            }
            .clipShape(Capsule())
            .frame(height: isSegmented ? 3 : 2.5)
            .accessibilityHidden(true)
        }
    }
}

extension LimitWindow {
    /// 悬停提示：具体的重置时间，和细条的含义。
    func resetHelp(at now: Date) -> String {
        guard let r = resetsAt, r > now else { return countdownText(at: now) }
        let sameDay = Calendar.current.isDate(r, inSameDayAs: now)
        let time = sameDay ? r.formatted(date: .omitted, time: .shortened) : r.formatted(.dateTime.month().day().hour().minute())
        return (resetIsEstimated == true ? "约 " : "") + time + " 重置。细条是离重置还剩的时间，额度条比它短，说明用得偏快。"
    }
}
