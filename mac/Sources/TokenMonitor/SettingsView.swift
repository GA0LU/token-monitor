import MonitorCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        TabView(selection: $model.settingsTab) {
            GeneralSettings().tabItem { Label("通用", systemImage: "gearshape") }.tag(AppModel.SettingsTab.general)
            ProviderSettings().tabItem { Label("服务商", systemImage: "creditcard") }.tag(AppModel.SettingsTab.providers)
        }
        .frame(width: 520)
    }
}

struct GeneralSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmStatusLine = false
    @Environment(\.openWindow) private var openWindow
    @State private var confirmGrok = false
    @State private var showBilling = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { model.statusLineOn },
                    set: { on in if on { confirmStatusLine = true } else { model.setStatusLine(false) } })) {
                    Text("Claude 状态栏（备用）")
                    Text("Claude 额度默认自动读取。读不到时再开启这项，它使用 Claude Code 的状态栏功能。")
                }
                LabeledContent {
                    HStack {
                        if model.gemini == .web { Button("退出并清除") { model.signOutGoogle() } }
                        if model.gemini != nil { Button("关闭") { model.setGemini(nil) } }
                        Button(model.gemini == nil ? "选择…" : "更改…") { model.showGemini(.choose); openWindow(id: "gemini") }
                    }
                } label: {
                    Text("Gemini")
                    Text(model.gemini.map { "来源：\($0.title)" } ?? "未开启")
                }
                Toggle(isOn: Binding(
                    get: { model.grokOn },
                    set: { on in if on { confirmGrok = true } else { model.setGrok(false) } })) {
                    Text("读取 Grok Build 登录（旧版）")
                    Text("Grok 默认用官方命令行工具的登录。只有旧版 Grok Build（原 Cursor）才需要开启这项。")
                }
            } header: {
                Text("剩余额度")
            } footer: {
                Text("OpenAI（Codex）和 Grok 使用各自官方命令行工具的登录，自动读取。")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Toggle("登录时启动", isOn: Binding(get: { model.launchesAtLogin }, set: { model.launchesAtLogin = $0 }))
            }
            Section { Toggle("显示 API 账单设置（可选）", isOn: $showBilling) }
            if showBilling { ForEach(AccountKind.allCases) { AccountRow(kind: $0) } }
            if let m = model.message { Text(m).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .frame(height: showBilling ? 620 : 440)
        .confirmationDialog("修改 Claude Code 设置？", isPresented: $confirmStatusLine) {
            Button("开启") { model.setStatusLine(true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会在 ~/.claude/settings.json 里设置 statusLine，并先备份原文件。你现有的状态栏会继续显示，关闭此项时会恢复原设置。")
        }
        .confirmationDialog("读取 Grok Build 的登录？", isPresented: $confirmGrok) {
            Button("开启") { model.setGrok(true) }
            Button("取消", role: .cancel) {}
        } message: { Text(Consent.grok) }
    }
}

private struct AccountRow: View {
    @EnvironmentObject private var model: AppModel
    let kind: AccountKind
    @State private var key = ""

    var body: some View {
        Section(kind.title) {
            if model.savedAccounts.contains(kind) {
                HStack {
                    Label("已保存在钥匙串", systemImage: "key.fill")
                    Spacer()
                    Button("移除", role: .destructive) { model.remove(kind) }
                }
                if let s = model.snapshot?.vendors.first(where: { $0.vendor == kind.vendor })?.statuses.first(where: { $0.name == "API 账单" }) {
                    StatusRow(status: s)
                }
            } else {
                HStack {
                    SecureField("密钥", text: $key)
                    Button("保存") { model.save(key, for: kind); key = "" }.disabled(key.isEmpty)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(kind.help).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Link("打开控制台", destination: kind.consoleURL).font(.caption)
            }
        }
    }
}
