import AppKit
import MonitorCore
import SwiftUI

/// 「连接 Gemini」窗口：选来源、登录 Google、开系统权限都在这里，可以随时返回。
struct GeminiSetupView: View {
    @EnvironmentObject private var model: AppModel
    var showsFullDisk = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.geminiPage != .choose {
                Button { model.showGemini(.choose) } label: { Label("换一种方式", systemImage: "chevron.left") }
                    .buttonStyle(.borderless).padding(.horizontal, 20).padding(.top, 14)
            }
            switch model.geminiPage {
            case .choose: SourceChooser()
            case .login: GoogleLogin(session: model.geminiWeb)
            case .permission: PermissionGuide(showsFullDisk: showsFullDisk)
            }
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { model.geminiWeb.closeLogin() }
    }
}

extension GeminiSource {
    var title: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .web: return "登录 Google"
        case .chrome: return "读取 Chrome 的登录"
        }
    }
    var symbol: String {
        switch self {
        case .antigravity: return "terminal"
        case .web: return "person.crop.circle"
        case .chrome: return "globe"
        }
    }
    var detail: String {
        switch self {
        case .antigravity: return "用 Google 官方命令行工具查询，不用系统权限，也不消耗额度。显示的是 Antigravity 里的 Gemini 额度，可能和网页版不同。"
        case .web: return "在 Token Monitor 的窗口里登录，读取 Gemini 网页版的额度。Google 可能会拒绝在应用内登录。"
        case .chrome: return "读取 Gemini 网页版的额度，不用再登录，但要在系统设置里开权限。"
        }
    }
}

private struct SourceChooser: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("从哪里读取 Gemini 额度？").font(.title2.weight(.semibold))
            ForEach(GeminiSource.allCases, id: \.self) { s in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: s.symbol).font(.title2).foregroundStyle(.secondary).frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(s.title).font(.headline)
                            if s == .antigravity { Text("推荐").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 1).background(.quaternary, in: Capsule()) }
                        }
                        Text(s.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if model.gemini == s { Label("使用中", systemImage: "checkmark").font(.callout).foregroundStyle(.secondary) }
                    else { Button("使用") { model.choose(s) }.accessibilityLabel("使用\(s.title)") }
                }
                .padding(14).background(.quinary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(20)
    }
}

private struct GoogleLogin: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: GeminiWebSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").foregroundStyle(.secondary)
                Text(session.host.isEmpty ? "正在连接 Google" : session.host).font(.callout.weight(.medium)).textSelection(.enabled)
                if session.isLoading { ProgressView().controlSize(.small) }
                Spacer()
                Button { session.reloadLogin() } label: { Label("重新载入", systemImage: "arrow.clockwise").labelStyle(.iconOnly) }.buttonStyle(.borderless).help("重新载入")
            }
            Text("这是 Google 的官方登录页。Token Monitor 不读取你输入的内容，登录只保存在这个 app 里。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let p = session.problem { Label(p, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            GeminiLoginView(session: session).frame(height: 540).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text("如果 Google 提示「此浏览器或应用可能不安全」，说明它不允许在应用内登录，请点左上角换一种方式。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }
}

private struct PermissionGuide: View {
    @EnvironmentObject private var model: AppModel
    @State var showsFullDisk = false
    private let app = Bundle.main.bundleURL
    private var isDone: Bool { model.chromeAccess == .allowed }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("允许读取 Chrome 的数据").font(.title2.weight(.semibold))
                Text("macOS 不会为这项权限弹窗，需要你亲自打开。Token Monitor 只用它读取 Chrome 里的 Google 登录。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            step("1", done: isDone, title: "打开开关") {
                Text("在「文件与文件夹」里找到 Token Monitor，打开它下面的 Chrome 开关。").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("打开「文件与文件夹」") { SystemSettings.open("Privacy_FilesAndFolders") }.buttonStyle(.borderedProminent)
            }
            step("2", done: isDone, title: isDone ? "已经可以读取" : "等待权限生效") {
                if isDone {
                    Text("正在查询 Gemini 额度。系统可能会再问一次「Chrome Safe Storage」，选「始终允许」。").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("完成") { NSApp.keyWindow?.close() }
                } else {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("打开后这里会自动打勾。如果没有变化，重新打开 app。").foregroundStyle(.secondary) }
                    Button("重新打开 Token Monitor") { model.relaunch() }
                }
            }
            if !isDone {
                DisclosureGroup("列表里没有 Token Monitor？", isExpanded: $showsFullDisk) {
                    HStack(alignment: .top, spacing: 14) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 56, height: 56)
                            .onDrag { NSItemProvider(object: app as NSURL) }
                            .help("拖到系统设置的列表里").accessibilityLabel("Token Monitor 图标，可拖到系统设置的列表里")
                        VStack(alignment: .leading, spacing: 8) {
                            Text("改用「完全磁盘访问权限」：把左边的图标拖进列表，再打开开关。").fixedSize(horizontal: false, vertical: true)
                            Text("这项权限范围很大，会让 app 能读取这台 Mac 上几乎所有文件。").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Button("打开「完全磁盘访问权限」") { SystemSettings.open("Privacy_AllFiles") }
                                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([app]) }
                            }
                        }
                    }
                    .padding(.top, 8)
                }
            }
        }
        .padding(20)
        .task { await model.watchChromeAccess() }
    }

    private func step(_ n: String, done: Bool, title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle").font(.title2)
                .foregroundStyle(done ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 8) { Text(title).font(.headline); content() }
            Spacer(minLength: 0)
        }
        .padding(14).background(.quinary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

enum SystemSettings {
    @MainActor static func open(_ page: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(page)")!)
    }
}
