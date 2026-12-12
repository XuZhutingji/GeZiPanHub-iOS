import SwiftUI
import WebKit

/// 在 App 内直接登录夸克 / UC 网页版，登录完成后自动抓 Cookie。
/// 关键点：必须伪装桌面浏览器。用 iPhone UA 打开 pan.quark.cn 只会拿到
/// 一个「立即下载夸克 App」的推广页，根本出不来登录框。
struct LoginSheet: View {
    let pan: PanKind
    let onDone: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var cookieText = ""
    @State private var hasCredential = false
    @State private var hint = "在下面用账号登录（可扫码），登录完点右上角「保存并关闭」"

    private var domain: String { pan == .uc ? "uc.cn" : "quark.cn" }

    private var startURL: URL {
        URL(string: pan == .uc ? "https://drive.uc.cn/list" : "https://pan.quark.cn/list#/list")!
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: hasCredential ? "checkmark.seal.fill" : "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(hasCredential ? Theme.brand : Theme.ink3)
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(hasCredential ? Theme.brand : Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.brandSoft)

                WebLoginView(url: startURL, domain: domain) { text in
                    cookieText = text
                    let has = text.contains("__puus=") || text.contains("__pus=") || text.contains("__uid=")
                    if has && !hasCredential {
                        hasCredential = true
                        hint = "看起来已登录，点右上角「保存并关闭」"
                    }
                }
            }
            .navigationTitle(pan == .uc ? "登录 UC 网盘" : "登录夸克")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存并关闭") {
                        if !cookieText.isEmpty { onDone(cookieText) }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

private struct WebLoginView: UIViewRepresentable {
    let url: URL
    let domain: String
    let onCookies: (String) -> Void

    /// 桌面 Chrome UA。不给它就会掉进手机推广页。
    private static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/112.0.0.0 Safari/537.36"

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = Self.desktopUA
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        context.coordinator.start(domain: domain, onCookies: onCookies)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        private var timer: Timer?
        private var domain = ""
        private var onCookies: ((String) -> Void)?

        func start(domain: String, onCookies: @escaping (String) -> Void) {
            self.domain = domain
            self.onCookies = onCookies
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.sniff()
            }
        }

        deinit {
            timer?.invalidate()
        }

        private func sniff() {
            let scopedDomain = domain
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self, !scopedDomain.isEmpty else { return }
                // 只留夸克/UC 自己的凭证类 Cookie：WebKit 里还堆着一堆统计、AB 实验的键，
                // 全塞进请求头会让 Cookie 头超长，网关直接回 400。
                let parts = cookies
                    .filter { cookie in
                        guard cookie.domain.contains(scopedDomain), !cookie.value.isEmpty else { return false }
                        return cookie.name.hasPrefix("__") || cookie.name == "b_user_access"
                    }
                    .map { "\($0.name)=\($0.value)" }
                guard !parts.isEmpty else { return }
                let text = parts.joined(separator: "; ")
                DispatchQueue.main.async {
                    self.onCookies?(text)
                }
            }
        }
    }
}
