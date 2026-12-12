import SwiftUI
import WebKit

/// PanHub 微信登录：在 WKWebView 里打开官方站，用户按站内流程完成
/// 「关注公众号 + 验证码」（或小程序扫码）登录，不绕过任何校验。
///
/// token 的产生与存放（依据 PanHub 前端 src/api/auth.ts）：
/// wx-auth SDK 登录成功后把 token 写进当前域名（panhub.shenzjd.com）的
/// Cookie `wxauth-token`，JS 写入、非 HttpOnly，因此能从
/// WKWebsiteDataStore 的 httpCookieStore 读到；读到后存 Keychain，
/// 之后搜索/获取请求以 Authorization: Bearer 携带（后端优先识别 Bearer）。
struct PanHubLoginSheet: View {
    /// 登录成功（拿到新 token）时回调
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var foundToken = false
    @State private var hint = "在下面完成 PanHub 登录（关注公众号 + 输入验证码），登录后会自动识别"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: foundToken ? "checkmark.seal.fill" : "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(foundToken ? Theme.brand : Theme.ink3)
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(foundToken ? Theme.brand : Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.brandSoft)

                PanHubWebView { token in
                    guard !foundToken else { return }
                    foundToken = true
                    PanHubTokenStore.save(token)
                    hint = "已登录，点右上角「完成」即可"
                }
            }
            .navigationTitle("登录 PanHub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        if foundToken { onDone() }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!foundToken)
                }
            }
        }
    }
}

private struct PanHubWebView: UIViewRepresentable {
    let onToken: (String) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 用默认数据仓：登录 Cookie 要能被 httpCookieStore 读到，
        // 且下次打开登录页时站内登录态还在，不用重复验证
        config.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: config)
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: PanHubClient.siteURL,
                            cachePolicy: .reloadIgnoringLocalCacheData))
        context.coordinator.start(onToken: onToken)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        private var timer: Timer?
        private var onToken: ((String) -> Void)?
        private var lastSeen = ""

        func start(onToken: @escaping (String) -> Void) {
            self.onToken = onToken
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.sniff()
            }
        }

        deinit {
            timer?.invalidate()
        }

        private func sniff() {
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self else { return }
                // 只认官方站域名下的 wxauth-token（auth.ts 的 TOKEN_COOKIE）
                let match = cookies.first {
                    $0.name == "wxauth-token"
                        && $0.domain.contains("shenzjd.com")
                        && !$0.value.isEmpty
                }
                guard let raw = match?.value else { return }
                // auth.ts 读取时做 decodeURIComponent，这里同样解一次
                let token = raw.removingPercentEncoding ?? raw
                guard !token.isEmpty, token != self.lastSeen else { return }
                self.lastSeen = token
                DispatchQueue.main.async {
                    self.onToken?(token)
                }
            }
        }
    }
}
