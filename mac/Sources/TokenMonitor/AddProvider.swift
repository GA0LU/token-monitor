import MonitorCore
import MonitorUI
import SwiftUI

/// 添加时先选服务商再填表单；修改时直接进表单。
struct ProviderSheet: View {
    let editor: AppModel.ProviderEditor
    @State private var picked: ProviderConfig?
    @State private var query = ""

    var body: some View {
        if case .edit(let c) = editor { form(c, back: nil) }
        else if let picked { form(picked) { self.picked = nil } }
        else { ProviderPicker(query: $query) { picked = $0 } }
    }
    @ViewBuilder private func form(_ c: ProviderConfig, back: (() -> Void)?) -> some View {
        if c.kind == .manual { ManualForm(config: c, isNew: back != nil, back: back) } else { ProviderForm(config: c, isNew: back != nil, back: back) }
    }
}

struct ProviderPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var query: String
    let pick: (ProviderConfig) -> Void
    @FocusState private var isSearching: Bool

    private var isEmpty: Bool { query.trimmingCharacters(in: .whitespaces).isEmpty }
    var body: some View {
        let found = ProviderCatalog.search(query)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索服务商，例如：通义、豆包、GLM", text: $query).textFieldStyle(.plain).focused($isSearching)
                    .onSubmit { if let first = found.first { choose(first) } }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).help("清除").accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(14)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if isEmpty {
                        ForEach(ProviderGroup.allCases) { g in
                            Text(g.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 12).padding(.bottom, 4).padding(.horizontal, 10)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(ProviderCatalog.items(in: g)) { item in PickerRow(item: item) { choose(item) } }
                        }
                    } else if !found.isEmpty {
                        ForEach(found) { item in PickerRow(item: item) { choose(item) } }
                        Text("不是要找的？").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 16).padding(.bottom, 4).padding(.horizontal, 10)
                        own
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("没有找到「\(query)」").font(.headline)
                            Text("可以自己添加，名字会带过去。").font(.callout).foregroundStyle(.secondary)
                        }
                        .padding(10)
                        own
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 12)
            }
            Divider()
            HStack { Spacer(); Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction) }.padding(14)
        }
        .frame(width: 480, height: 600)
        .onAppear { isSearching = true }
    }

    /// 自己添加的两个入口，名字用搜索时输入的。
    @ViewBuilder private var own: some View {
        ForEach([ProviderKind.custom, .manual]) { k in
            PickerRow(item: .kind(k)) { pick(ProviderConfig(kind: k, name: String(query.trimmingCharacters(in: .whitespaces).prefix(40)))) }
        }
    }
    private func choose(_ item: CatalogItem) {
        switch item {
        case .kind(let k): pick(ProviderConfig(kind: k, name: ""))
        case .preset(let p):
            var c = ProviderConfig(kind: .manual, name: p.name)
            c.icon = p.icon; c.currency = p.unit; c.website = p.website
            pick(c)
        }
    }
}

private struct PickerRow: View {
    let item: CatalogItem, action: () -> Void
    @State private var isHovering = false
    private var symbol: String? { item == .kind(.custom) ? "link" : item == .kind(.manual) ? "square.and.pencil" : nil }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 30, height: 30)
                        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else { ProviderBadge(item.title, icon: item.icon, size: 30) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                    Text(item.shows).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(isHovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// 币种，或自己填的单位（积分、次、Token）。
struct UnitPicker: View {
    @Binding var unit: String
    var allowsOther = false
    private static let known = ["CNY", "USD", "EUR", "HKD", "JPY", "GBP"]
    private static let names = ["CNY": "人民币 ¥", "USD": "美元 $", "EUR": "欧元 €", "HKD": "港币 HK$", "JPY": "日元 JP¥", "GBP": "英镑 £"]
    private var isOther: Bool { !Self.known.contains(unit) }
    var body: some View {
        Picker(allowsOther ? "单位" : "币种", selection: Binding(get: { isOther ? "" : unit }, set: { unit = $0.isEmpty ? "积分" : $0 })) {
            ForEach(Self.known, id: \.self) { Text(Self.names[$0]!).tag($0) }
            if allowsOther { Text("其他单位").tag("") }
        }
        if allowsOther, isOther {
            TextField("单位名称", text: Binding(get: { unit }, set: { unit = String($0.prefix(12)) }), prompt: Text("例如：积分、次、Token"))
        }
    }
}

struct TintPicker: View {
    @Binding var tint: String?
    var body: some View {
        Picker("图标颜色", selection: $tint) {
            Text("默认").tag(String?.none)
            ForEach(ProviderTint.allCases) { Text($0.title).tag(Optional($0.rawValue)) }
        }
    }
}

/// 不联网，也不需要密钥。
struct ManualForm: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var config: ProviderConfig
    let isNew: Bool
    var back: (() -> Void)?
    @State private var remaining: Double?
    @State private var total: Double?
    @State private var hasDate = false
    @State private var date = Calendar.current.date(byAdding: .month, value: 1, to: Calendar.current.startOfDay(for: Date()))!
    @State private var resets = false
    @State private var site = ""
    @State private var problem: String?

    init(config: ProviderConfig, isNew: Bool, back: (() -> Void)? = nil) {
        _config = State(initialValue: config); self.isNew = isNew; self.back = back
        _site = State(initialValue: config.website ?? "")
        if let m = config.manual {
            _remaining = State(initialValue: m.remaining); _total = State(initialValue: m.total); _resets = State(initialValue: m.resets)
            if let d = m.endsAt { _hasDate = State(initialValue: true); _date = State(initialValue: d) }
        }
    }

    private var name: String { config.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var unit: String { config.currency.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !name.isEmpty && name.count <= 40 && !unit.isEmpty && remaining != nil && (total ?? 1) > 0 }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("名称", text: $config.name, prompt: Text("例如：Gemini API"))
                    if config.icon == nil { TintPicker(tint: $config.tint) }
                } footer: { note("手动记录不联网，也不需要密钥。用过之后点卡片上的「更新数字」改一下就行。") }
                Section {
                    UnitPicker(unit: $config.currency, allowsOther: true)
                    TextField("当前剩余", value: $remaining, format: .number, prompt: Text("必填"))
                    TextField("总额", value: $total, format: .number, prompt: Text("可不填，填了会显示进度条"))
                }
                Section {
                    Toggle("有到期或重置日期", isOn: $hasDate)
                    if hasDate {
                        Picker("到这一天", selection: $resets) { Text("到期").tag(false); Text("重置").tag(true) }.pickerStyle(.segmented)
                        DatePicker("日期", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    }
                }
                Section {
                    TextField("官网链接", text: $site, prompt: Text("可不填"))
                    TextField("低于多少时提醒", value: $config.lowLine, format: .number, prompt: Text("不提醒"))
                    Toggle("显示在菜单栏", isOn: $config.showsInMenu)
                    Toggle("显示在小组件", isOn: $config.showsInWidget)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack(spacing: 10) {
                if let back { Button("返回", action: back) }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2) }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save).keyboardShortcut(.defaultAction).disabled(!canSave)
            }
            .font(.callout).padding(14)
        }
        .frame(width: 480, height: 600)
    }
    private func note(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save() {
        guard let remaining, remaining.isFinite else { return }
        let link = site.trimmingCharacters(in: .whitespacesAndNewlines)
        guard link.isEmpty || ProviderLink.url(link) != nil else { problem = "官网链接要以 https:// 开头"; return }
        let old = config.manual, now = Date(), end = hasDate ? date : nil
        var c = config
        c.name = name; c.currency = unit; c.website = link.isEmpty ? nil : link
        // 只改了别的内容时，保留原来的更新时间；换了日期，倒计时重新开始算。
        c.manual = ManualRecord(remaining: remaining, total: total, endsAt: end, resets: resets, updatedAt: old?.remaining == remaining ? old!.updatedAt : now,
                                startedAt: old?.endsAt == end ? old?.startedAt : now)
        let final = c
        Task { do { try await model.saveProvider(final, typed: ProviderSecret(key: "")); dismiss() } catch { problem = error.localizedDescription } }
    }
}
