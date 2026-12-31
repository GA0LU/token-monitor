import AppKit
import MonitorCore
import SwiftUI
import WidgetKit

extension ProviderBalance {
    public var color: Color { level == .empty ? .red : level == .low ? .orange : .primary }
    /// 不只靠颜色区分。
    public var levelText: String? { level == .empty ? "余额不足" : level == .low ? "余额偏低" : nil }
    /// 一行里放得下的数字：金额，或套餐里最紧张的那个百分比。
    public func shortText(at now: Date) -> String {
        if reading?.windows != nil { return tightestWindow(at: now)?.remainingText(at: now) ?? "–" }
        // 只有花费时要写明，不能让人当成余额。
        if let a = amountText { return reading?.isUnlimited != true && reading?.main?.remaining == nil ? "已用 \(a)" : a }
        return error == nil ? "正在查询" : "读取失败"
    }
    public func shortColor(at now: Date) -> Color {
        if reading?.windows != nil { return tightestWindow(at: now)?.textColor(at: now) ?? .secondary }
        return amountText == nil ? .secondary : color
    }
}

/// 首字图标可选的颜色。
public enum ProviderTint: String, CaseIterable, Identifiable, Sendable {
    case blue, purple, pink, orange, green, teal
    public var id: String { rawValue }
    public var color: Color {
        switch self {
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        case .orange: return .orange
        case .green: return .green
        case .teal: return .teal
        }
    }
    public var title: String { ["blue": "蓝色", "purple": "紫色", "pink": "粉色", "orange": "橙色", "green": "绿色", "teal": "青色"][rawValue]! }
}

/// 服务商图标来自 LobeHub Icons（MIT）。先画成小位图，小组件不用处理矢量图。
@MainActor
enum ProviderIcons {
    private static var cache: [String: NSImage] = [:]
    static func image(_ name: String) -> NSImage? {
        if let c = cache[name] { return c }
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Icons/\(name).svg"), let svg = NSImage(contentsOf: url),
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 96, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: 32, height: 32)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        svg.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: rep.size); image.addRepresentation(rep)
        // 单色图标跟着文字颜色走，深色模式下也看得清。
        image.isTemplate = !name.hasSuffix("-color")
        cache[name] = image
        return image
    }
}

/// 有图标用图标，没有就用名字的第一个字。
public struct ProviderBadge: View {
    let name: String, icon: String?, tint: String?, size: CGFloat
    public init(_ name: String, icon: String? = nil, tint: String? = nil, size: CGFloat) { self.name = name; self.icon = icon; self.tint = tint; self.size = size }
    public init(_ b: ProviderBalance, size: CGFloat) { self.init(b.name, icon: b.icon ?? b.kind.info.icon, tint: b.tint, size: size) }

    private var color: Color? { tint.flatMap(ProviderTint.init)?.color }
    public var body: some View {
        Group {
            if let icon, let image = ProviderIcons.image(icon) {
                picture(Image(nsImage: image).resizable()).scaledToFit().padding(size * 0.17)
            } else {
                Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                    .font(.system(size: size * 0.5, weight: .semibold, design: .rounded)).foregroundStyle(color ?? .primary)
            }
        }
        .frame(width: size, height: size)
        // 彩色图标里常有黑色笔画，统一放在白底上，深色模式也看得清。
        .background(icon?.hasSuffix("-color") == true ? Color.white : (color ?? .primary).opacity(color == nil ? 0.08 : 0.18), in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .accessibilityHidden(true)
    }
    @ViewBuilder private func picture(_ image: Image) -> some View {
        if #available(macOS 15.0, *) { image.widgetAccentedRenderingMode(.desaturated) } else { image }
    }
}

/// 只有知道总额时才画。颜色只跟用户设的提醒线走，不按百分比变色。
struct BalanceBar: View {
    let balance: ProviderBalance
    var body: some View {
        if let f = balance.fraction {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.12))
                    if f > 0 { Capsule().fill((balance.level == .normal ? Color.green : balance.color).gradient).frame(width: max(g.size.height, g.size.width * f)).widgetAccentable() }
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
    }
}

/// 主窗口和菜单栏共用：大号剩余金额，下面是花费和更新时间。
public struct BalanceSummary: View {
    let balance: ProviderBalance, now: Date, isLarge: Bool
    public init(_ balance: ProviderBalance, now: Date, isLarge: Bool) { self.balance = balance; self.now = now; self.isLarge = isLarge }

    public var body: some View {
        VStack(alignment: .leading, spacing: isLarge ? 8 : 4) {
            if let windows = balance.reading?.windows {
                let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                layout { ForEach(windows, id: \.minutes) { LimitBar($0, now: now) } }
                footer
            } else if let amount = balance.amountText {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(balance.amountLabel(at: now)).font(isLarge ? .callout : .caption).foregroundStyle(.secondary)
                    Text(amount).font(isLarge ? .title.weight(.semibold) : .headline).fontDesign(.rounded).monospacedDigit().foregroundStyle(balance.color)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    if let t = balance.levelText { Text(t).font(.caption).foregroundStyle(balance.color) }
                }
                BalanceBar(balance: balance)
                if let p = balance.reading?.period, balance.manual == nil || p.end > now {
                    TimeBar(window: p.window, now: now).padding(.top, -1)
                    Text(p.text(at: now)).font(.caption2).fontDesign(.rounded).monospacedDigit().foregroundStyle(.secondary)
                }
                // 其他币种单独列出，不相加。
                ForEach(balance.reading?.amounts.dropFirst() ?? [], id: \.currency) { m in
                    if let left = m.remaining { Text("另有 \(Format.money(left, m.currency))").font(.caption).foregroundStyle(.secondary) }
                }
                if isLarge, let w = balance.weekText(at: now) { Text(w).font(.caption).foregroundStyle(.secondary) }
                footer
            } else if balance.error == nil {
                Text("正在查询").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    /// 最后一行：花费或说明，以及更新时间。
    private var footer: some View {
        HStack(spacing: 4) {
            if let m = balance.manualText(at: now) { Text(m.text) } else {
                if let s = balance.spendText(at: now) { Text(s).help(balance.estimate == nil ? "由服务商提供" : "按余额下降估算，充值不计入") }
                if let n = balance.reading?.note { Text(n) }
                Spacer(minLength: 4)
                if let r = balance.reading { Text("更新于 \(time(r.observedAt))") }
            }
        }
        .font(isLarge ? .caption : .caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
    }
    private func time(_ d: Date) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(.dateTime.month().day().hour().minute())
    }
}
