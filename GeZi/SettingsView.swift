import SwiftUI

private enum SettingsSheet: String, Identifiable {
    case cookie, login, about
    var id: String { rawValue }
}

struct SettingsView: View {
    @EnvironmentObject private var center: DownloadCenter

    @AppStorage("gezi.connections") private var connections: Int = 16
    @AppStorage("gezi.cookie") private var cookie: String = ""

    @State private var sheet: SettingsSheet?

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (build \(build))"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        downloadCard
                        accountCard
                        storageCard
                        aboutCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $sheet) { item in
                switch item {
                case .cookie:
                    CookieEditor(text: $cookie)
                case .login:
                    LoginSheet(pan: .quark) { cookie in
                        PanAPI.shared.saveCookie(cookie)
                    }
                case .about:
                    AboutSheet(version: version)
                }
            }
        }
    }

    private var downloadCard: some View {
        CardBox("下载") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("同时连接数")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Picker("", selection: $connections) {
                        Text("4").tag(4)
                        Text("8").tag(8)
                        Text("16").tag(16)
                        Text("24").tag(24)
                        Text("32").tag(32)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                Text("网盘多为单连接限速，默认 16 路；速度还慢可试 24/32，网络差时调小更稳。改动对新任务和继续的任务生效。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink3)
            }
        }
    }

    private var accountCard: some View {
        CardBox("账号（可选）") {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    sheet = .cookie
                } label: {
                    HStack {
                        Text(cookie.isEmpty ? "未填写 Cookie" : "已填写 Cookie（\(cookie.count) 字符）")
                            .font(.system(size: 14))
                            .foregroundStyle(cookie.isEmpty ? Theme.ink3 : Theme.ink)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.ink3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button {
                    sheet = .login
                } label: {
                    HStack {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.brand)
                        Text("在 App 里网页登录，自动抓 Cookie")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.brand)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.ink3)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Text("夸克/UC 现在只允许游客直连单张图片，压缩包、视频这类必须登录。登录后取直链不再受限。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var storageCard: some View {
        CardBox("存储") {
            VStack(spacing: 0) {
                Button {
                    center.clearFinished()
                } label: {
                    HStack {
                        Text("清空已完成任务")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Text("\(center.items.filter { $0.status == .finished }.count) 条")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink3)
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().overlay(Theme.line)

                HStack {
                    Text("文件保存位置")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Text("App 文档 / 下载")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink3)
                }
                .padding(.vertical, 10)
            }
        }
    }

    private var aboutCard: some View {
        CardBox("关于") {
            VStack(spacing: 0) {
                HStack {
                    Text("版本")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Text(version)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink3)
                }
                .padding(.vertical, 10)

                Divider().overlay(Theme.line)

                Button {
                    sheet = .about
                } label: {
                    HStack {
                        Text("开源许可与致谢")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.ink3)
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct CookieEditor: View {
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var draftFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.bg.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 10) {
                    Text("粘贴一整行 Cookie（形如 a=1; b=2）")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink3)
                    TextEditor(text: $draft)
                        .focused($draftFocused)
                        .font(.system(size: 12, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .background(Theme.card)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Theme.line, lineWidth: 0.5)
                        )
                    Spacer(minLength: 0)
                }
                .padding(16)
            }
            .navigationTitle("Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { draftFocused = false }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear { draft = text }
        }
    }
}

private struct AboutSheet: View {
    let version: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.bg.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("鸽子下载 · iOS")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("版本 \(version)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink3)
                        Divider().overlay(Theme.line)
                        Text("这个 App 是对开源项目 GeZi-downloader 的 iOS 重写：借用它的分享链接解析思路与「多连接直链下载」方案，界面与实现为全新编写，不做网页壳。")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("上游项目按 AGPL-3.0 授权，本 App 同样以 AGPL-3.0 发布，源码随包提供。")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("仅用于下载你本人有权访问的分享内容。")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink3)
                    }
                    .padding(20)
                }
            }
            .navigationTitle("许可")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
