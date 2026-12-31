import MonitorCore
import MonitorUI
import SwiftUI

extension ProviderConfig {
    /// 用户没有起名时用服务商的名字。
    var defaultName: String { kind == .aliyun ? "阿里云账号" : kind == .tencent ? "腾讯云账号" : kind == .volcengine ? "火山引擎账号" : kind.group == .relays ? host ?? kind.title : kind == .custom ? "" : kind.title }
    var console: URL? { siteInfo.flatMap { URL(string: $0.console) } }
}

struct ProviderSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var deleting: ProviderConfig?

    var body: some View {
        VStack(spacing: 0) {
            if model.providers.isEmpty {
                ContentUnavailableView {
                    Label("还没有服务商", systemImage: "creditcard")
                } description: {
                    Text("查看 API 余额和套餐限额。没有接口的服务也可以手动记录。")
                } actions: {
                    Button("添加服务商") { model.addProvider() }.buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    ForEach(model.providers) { c in
                        HStack(spacing: 10) {
                            ProviderBadge(c.name, icon: c.icon ?? c.kind.info.icon, tint: c.tint, size: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.name).lineLimit(1)
                                Text([.custom, .newapi, .litellm].contains(c.kind) ? c.host ?? c.kind.title : c.kind.title).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let b = model.snapshot?.balances?.first(where: { $0.id == c.id }) {
                                Text(b.reading == nil ? "–" : b.shortText(at: Date())).fontDesign(.rounded).monospacedDigit().foregroundStyle(b.shortColor(at: Date()))
                                if b.error != nil { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(b.error!).accessibilityLabel("读取失败") }
                            }
                            Button("编辑") { model.editProvider(c.id) }
                            Button { deleting = c } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("删除").accessibilityLabel("删除\(c.name)")
                        }
                        .padding(.vertical, 4)
                    }
                    .onMove(perform: model.moveProviders)
                }
                Divider()
                HStack {
                    Button { model.addProvider() } label: { Label("添加服务商", systemImage: "plus") }
                    Spacer()
                    Text("拖动可以调整顺序").font(.caption).foregroundStyle(.secondary)
                }
                .padding(12)
            }
            if let m = model.message { Text(m).font(.callout).foregroundStyle(.red).padding(.bottom, 10) }
        }
        .frame(height: 440)
        .sheet(item: $model.providerEditor) { ProviderSheet(editor: $0) }
        .confirmationDialog("删除「\(deleting?.name ?? "")」？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { c in
            Button("删除", role: .destructive) { model.deleteProvider(c.id) }
            Button("取消", role: .cancel) {}
        } message: { Text($0.kind == .manual ? "记录的数字会一起删除。" : "会同时从钥匙串里删除它的密钥。花费记录也会清除。") }
    }
}

/// 添加或修改。测试成功、看到数字以后才能保存。
struct ProviderForm: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var config: ProviderConfig
    let isNew: Bool
    var back: (() -> Void)?
    @State private var key = ""
    @State private var keyID = ""
    @State var fields: [NumericField] = []
    @State var result: ProviderBalance?
    @State private var problem: String?
    @State private var isTesting = false
    /// 测试通过时的内容；之后改了任何一项都要重新测试。
    @State private var tested: [String]?
    @State private var original: [String] = []
    @State private var task: Task<Void, Never>?

    private var kind: ProviderKind { config.kind }
    private var isRelay: Bool { kind.group == .relays }
    private var secret: ProviderSecret {
        if config.isKeyless == true { return ProviderSecret(key: "") }
        func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        return ProviderSecret(key: trim(key), keyID: kind.needsKeyID ? trim(keyID) : nil)
    }
    private var signature: [String] { config.connection + [secret.key, secret.keyID ?? ""] }
    private var hasAddress: Bool {
        kind == .custom ? BalanceClient.customURL(config.custom.url) != nil && config.custom.multiplier > 0 && !config.currency.trimmingCharacters(in: .whitespaces).isEmpty
            : !isRelay || BalanceClient.siteURL(config.site ?? "") != nil
    }
    /// 只改了 AccessKey ID 时，Secret 也要一起重填。
    private var hasKey: Bool { config.isKeyless == true || !secret.key.isEmpty || keepsKey && (secret.keyID ?? "").isEmpty }
    private var canTest: Bool { !isTesting && hasKey && hasAddress && (config.quotaPerUnit ?? 1) > 0 }
    /// 修改时不重填密钥也行，前提是仍发给同一个地址。
    private var keepsKey: Bool { !isNew && saved?.origin == config.origin && saved?.isKeyless != true }
    private var saved: ProviderConfig? { model.providers.first { $0.id == config.id } }
    private var name: String { config.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasName: Bool { name.count <= 40 && (kind != .custom || !name.isEmpty) }
    private var canSave: Bool { !isTesting && hasName && (tested == signature || !isNew && signature == original) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("服务商") {
                        HStack(spacing: 6) { if let i = kind.info.icon { ProviderBadge(kind.title, icon: i, size: 20) }; Text(kind.title) }
                    }
                    TextField("名称", text: $config.name, prompt: Text(config.defaultName.isEmpty ? "必填，例如：我的中转站" : config.defaultName))
                    if config.icon == nil { TintPicker(tint: $config.tint) }
                    if config.hasRegions {
                        Picker("站点", selection: $config.region) { Text("中国站").tag(ProviderRegion.china); Text("国际站").tag(ProviderRegion.global) }.pickerStyle(.segmented)
                    }
                } footer: { note(kind.info.help) }
                Section {
                    if isRelay { TextField("网址", text: optional($config.site), prompt: Text(verbatim: "https://api.example.com")) }
                    if kind == .custom {
                        TextField("查询网址", text: $config.custom.url, prompt: Text(verbatim: "https://api.example.com/v1/balance"))
                        Toggle("需要密钥", isOn: Binding(get: { config.isKeyless != true }, set: { config.isKeyless = $0 ? nil : true }))
                    }
                    if kind.needsKeyID { TextField(kind == .tencent ? "SecretId" : "AccessKey ID", text: $keyID, prompt: Text(keepsKey ? "已保存，不修改请留空" : "")) }
                    if config.isKeyless != true {
                        SecureField(kind == .custom ? "密钥" : kind.info.keyName, text: $key, prompt: Text(keepsKey ? "已保存，不修改请留空" : ""))
                        if kind == .custom {
                            TextField("请求头", text: $config.custom.header)
                            TextField("密钥前缀", text: $config.custom.prefix, prompt: Text("没有就留空"))
                        }
                    }
                    if kind == .xai { TextField("团队编号", text: optional($config.teamID), prompt: Text("可不填，会自动查")) }
                    if config.currencyIsChosen { UnitPicker(unit: $config.currency, allowsOther: kind == .custom || kind == .newapi) }
                    if kind == .newapi { TextField("多少额度等于 1 个单位", value: Binding(get: { config.quotaPerUnit ?? 500_000 }, set: { config.quotaPerUnit = $0 }), format: .number) }
                } footer: {
                    HStack(alignment: .firstTextBaseline) {
                        if config.isKeyless != true { Text("密钥只存在这台 Mac 的钥匙串里，\(config.host.map { "只发给 \($0)" } ?? "只发给你填写的网址")。") }
                        Spacer()
                        if let u = config.console { Link("获取密钥", destination: u) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                if kind == .custom, !fields.isEmpty || config.custom.remainingPath != nil || config.custom.usedPath != nil {
                    Section {
                        fieldPicker("剩余", $config.custom.remainingPath)
                        fieldPicker("已用", $config.custom.usedPath)
                        fieldPicker("总额", $config.custom.totalPath)
                        TextField("倍数", value: $config.custom.multiplier, format: .number.precision(.significantDigits(1...9)))
                    } header: { Text("选出对应的数字") } footer: { note("至少选剩余或已用。只有总额和已用时，会自动相减。接口以分为单位时，倍数填 0.01。") }
                }
                Section("显示") {
                    if !kind.info.isSpendOnly, kind.group != .plans {
                        TextField("低于多少时提醒", value: $config.lowLine, format: .number, prompt: Text("不提醒"))
                        TextField("总额（用来画进度条）", value: $config.fullAmount, format: .number, prompt: Text("可不填"))
                    }
                    if kind == .custom { TextField("官网链接", text: optional($config.website), prompt: Text("可不填")) }
                    Toggle("显示在菜单栏", isOn: $config.showsInMenu)
                    Toggle("显示在小组件", isOn: $config.showsInWidget)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack(spacing: 10) {
                if let back { Button("返回", action: back) }
                if isTesting { ProgressView().controlSize(.small); Text("正在测试").foregroundStyle(.secondary) }
                else if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(4).fixedSize(horizontal: false, vertical: true) }
                else if let r = result { Label(resultText(r), systemImage: "checkmark.circle").foregroundStyle(.green).lineLimit(2) }
                else if !fields.isEmpty { Text("选好数字后再测试一次").foregroundStyle(.secondary) }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("测试") { test() }.disabled(!canTest)
                Button("保存") { save() }.keyboardShortcut(.defaultAction).disabled(!canSave)
            }
            .font(.callout).padding(14)
        }
        .frame(width: 480, height: 600)
        .onAppear { if original.isEmpty { original = signature } }
        .onDisappear { task?.cancel() }
        .onChange(of: signature) { result = nil; problem = nil }
        .onChange(of: config.origin) { fields = [] }
        // 只跟着换默认值，不动用户自己填的数字。
        .onChange(of: config.usualLowLine) { old, new in if isNew && config.lowLine == old { config.lowLine = new } }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func optional(_ b: Binding<String?>) -> Binding<String> { Binding(get: { b.wrappedValue ?? "" }, set: { b.wrappedValue = $0.isEmpty ? nil : $0 }) }
    private func resultText(_ r: ProviderBalance) -> String {
        if let w = r.reading?.windows { return w.map { "\($0.label) \($0.remainingText(at: Date()) ?? "–")" }.joined(separator: "，") }
        return "\(r.amountLabel(at: Date())) \(r.amountText ?? "")"
    }

    private func fieldPicker(_ title: String, _ path: Binding<String?>) -> some View {
        Picker(title, selection: path) {
            Text("不使用").tag(String?.none)
            // 还没重新测试时，至少显示已选的那一个。
            if let p = path.wrappedValue, !fields.contains(where: { $0.path == p }) { Text(p).tag(Optional(p)) }
            ForEach(fields) { f in Text("\(f.path)：\(f.value.formatted())").tag(Optional(f.path)) }
        }
    }

    private func test() {
        problem = nil; result = nil; isTesting = true
        let current = config, typed = secret, mark = signature
        task = Task {
            defer { isTesting = false }
            do {
                let s = try model.secret(for: current, typed: typed)
                if current.kind == .custom {
                    let list = try await model.providerFields(current, s)
                    guard mark == signature else { return }
                    fields = list
                    if current.custom.remainingPath == nil && current.custom.usedPath == nil { return }
                }
                let r = try await model.testProvider(current, s)
                guard mark == signature else { return } // 测试途中又改了内容
                result = r; tested = mark
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func save() {
        var c = config
        c.name = name.isEmpty ? String(c.defaultName.prefix(40)) : name
        c.currency = c.currency.trimmingCharacters(in: .whitespaces)
        if let w = c.website, ProviderLink.url(w) == nil { problem = "官网链接要以 https:// 开头"; return }
        let final = c, typed = secret
        Task {
            do { try await model.saveProvider(final, typed: typed); dismiss() } catch { problem = error.localizedDescription }
        }
    }
}
