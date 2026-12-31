import MonitorCore
import SwiftUI

/// 小组件内容。放在共享模块里，app 也能离屏渲染它来检查外观。
public struct WidgetContent: View {
    public enum Size: String, CaseIterable, Sendable { case small, medium, large }
    public nonisolated static let staleAfter: TimeInterval = 45 * 60

    let snapshot: UsageSnapshot?, now: Date, size: Size
    /// 小号小组件只看一家：厂商名（如 claude）或自定义服务商的编号；nil 显示四家限额。
    let choice: String?
    public init(snapshot: UsageSnapshot?, now: Date, size: Size, choice: String? = nil) {
        self.snapshot = snapshot; self.now = now; self.size = size; self.choice = choice
    }

    public var body: some View {
        if let s = snapshot {
            switch size {
            case .small:
                if let choice { single(s, choice) } else { small(s) }
            case .medium: medium(s)
            case .large: large(s)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.50percent").font(.title2).foregroundStyle(.secondary)
                Text("打开 Token Monitor").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func isStale(_ s: UsageSnapshot) -> Bool { now.timeIntervalSince(s.generatedAt) > Self.staleAfter }
    private func balances(_ s: UsageSnapshot) -> [ProviderBalance] { (s.balances ?? []).filter(\.showsInWidget) }
    private func windows(_ v: VendorUsage) -> [LimitWindow] { v.limits?.windows ?? [] }

    /// 四个圆环，布局与系统电池小组件相同。数字取剩余最少的那个窗口。
    private func small(_ s: UsageSnapshot) -> some View {
        Grid(horizontalSpacing: 14, verticalSpacing: 8) {
            ForEach([0, 2], id: \.self) { row in
                GridRow {
                    ForEach(s.vendors.dropFirst(row).prefix(2)) { v in
                        VStack(spacing: 3) {
                            LimitRings(v, now: now, size: 46)
                            let least = windows(v).filter { !$0.isExpired(at: now) }.min { $0.remainingPercent < $1.remainingPercent }
                            Text(least?.text(at: now) ?? (windows(v).isEmpty ? v.emptyText : "–"))
                                .font(.caption2.weight(least == nil ? .regular : .semibold)).fontDesign(.rounded).monospacedDigit()
                                .foregroundStyle(least?.textColor(at: now) ?? .secondary).lineLimit(1)
                            if let least { TimeBar(window: least, now: now, isSegmented: false).frame(width: 46) }
                        }
                        .frame(width: 62)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(isStale(s) ? 0.5 : 1)
    }

    private func medium(_ s: UsageSnapshot) -> some View {
        VStack(spacing: 8) {
        // 有自定义服务商时，标题让位给下面一行余额。
        if balances(s).isEmpty { Text("剩余用量").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
        HStack(alignment: .top, spacing: 0) {
            ForEach(s.vendors) { v in
                VStack(spacing: 5) {
                    LimitRings(v, now: now, size: balances(s).isEmpty ? 58 : 42)
                    VStack(spacing: 5) {
                        if windows(v).isEmpty { Text(v.emptyText).foregroundStyle(.secondary) }
                        ForEach(windows(v), id: \.minutes) { w in
                            // 时间条紧贴自己那一行，和下一行隔开。
                            VStack(spacing: 1.5) {
                                HStack(spacing: 4) {
                                    Text(w.label).foregroundStyle(.secondary)
                                    Text(w.number(at: now)).fontWeight(.semibold).fontDesign(.rounded).monospacedDigit().foregroundStyle(w.textColor(at: now))
                                }
                                TimeBar(window: w, now: now, isSegmented: false).frame(width: 58)
                            }
                        }
                    }
                    .font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
            }
        }
        if !balances(s).isEmpty {
            Divider()
            HStack(spacing: 12) { ForEach(balances(s).prefix(3)) { balanceChip($0).frame(maxWidth: .infinity, alignment: .leading) } }
        }
        }
        .frame(maxHeight: .infinity)
        .opacity(isStale(s) ? 0.5 : 1)
    }

    private func large(_ s: UsageSnapshot) -> some View {
        VStack(spacing: 0) {
            let compact = !balances(s).isEmpty
            ForEach(s.vendors) { v in
                HStack(spacing: 14) {
                    VendorIcon(v.vendor, size: compact ? 32 : 38).opacity(windows(v).isEmpty ? 0.6 : 1)
                    VStack(alignment: .leading, spacing: compact ? 3 : 6) {
                        Text(v.vendor.name).font(.subheadline.weight(.semibold))
                        if windows(v).isEmpty { Text(v.emptyText).font(.caption).foregroundStyle(.secondary) }
                        else { HStack(alignment: .top, spacing: 16) { ForEach(windows(v), id: \.minutes) { LimitBar($0, now: now) } } }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
                if v.id != s.vendors.last?.id { Divider().padding(.leading, compact ? 46 : 52) }
            }
            if compact {
                Divider().padding(.bottom, 8)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                    ForEach(balances(s).prefix(4)) { balanceChip($0) }
                }
            }
            if isStale(s) {
                Text("数据停在 \(s.generatedAt.formatted(date: .omitted, time: .shortened))，请打开 app").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func balanceChip(_ b: ProviderBalance) -> some View {
        HStack(spacing: 6) {
            ProviderBadge(b, size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(b.name).font(.caption2).foregroundStyle(.secondary)
                Text(b.shortText(at: now)).font(.caption.weight(.semibold)).fontDesign(.rounded).monospacedDigit().foregroundStyle(b.shortColor(at: now))
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        // 这次没读到时，显示的是旧金额，调淡。
        .opacity(b.error != nil && b.reading != nil || b.manualText(at: now)?.isOld == true ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(b.name)
        .accessibilityValue([b.reading?.windows == nil ? b.amountLabel(at: now) : "", b.shortText(at: now), b.levelText ?? ""].joined(separator: " "))
    }

    /// 小号小组件里只显示选中的一家。
    @ViewBuilder private func single(_ s: UsageSnapshot, _ choice: String) -> some View {
        if let v = s.vendors.first(where: { $0.vendor.rawValue == choice }) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) { VendorIcon(v.vendor, size: 24); Text(v.vendor.name).font(.headline).lineLimit(1) }
                Spacer(minLength: 0)
                if windows(v).isEmpty { Text(v.emptyText).font(.callout).foregroundStyle(.secondary) }
                ForEach(windows(v), id: \.minutes) { LimitBar($0, now: now) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .opacity(isStale(s) ? 0.5 : 1)
        } else if let b = s.balances?.first(where: { $0.id.uuidString == choice }) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) { ProviderBadge(b, size: 26); Text(b.name).font(.headline).lineLimit(1) }
                Spacer(minLength: 0)
                Text(b.levelText ?? b.amountLabel(at: now)).font(.caption).foregroundStyle(b.levelText == nil ? .secondary : b.color)
                Text(b.shortText(at: now)).font(.title2.weight(.semibold)).fontDesign(.rounded).monospacedDigit().foregroundStyle(b.color).lineLimit(1).minimumScaleFactor(0.5)
                BalanceBar(balance: b)
                Text(b.error != nil && b.amountText != nil ? "上次的金额" : b.spendText(at: now) ?? " ").font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .opacity(isStale(s) ? 0.5 : 1)
        } else {
            Text("这个服务商已删除，请重新选择").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}
