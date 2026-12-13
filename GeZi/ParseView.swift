import SwiftUI

private struct DirLevel: Identifiable {
    let id: String
    let name: String
}

struct ParseView: View {
    @EnvironmentObject private var center: DownloadCenter
    @ObservedObject private var inbox = ParseInbox.shared

    @State private var linkText = ""
    @State private var busy = false
    @State private var errorText: String?
    @State private var share: ShareRef?
    @State private var stoken = ""
    @State private var shareTitle = ""
    @State private var levels: [DirLevel] = []
    @State private var entries: [CloudEntry] = []
    @State private var page = 1
    @State private var totalCount = 0
    @State private var loadingMore = false
    @State private var downloading: [String] = []
    @State private var toast: String?
    @State private var toastIsError = false
    @State private var showLogin = false
    @State private var loginPan: PanKind = .quark
    /// 已识别但下载还没接入的分享（阿里）：给明确提示并可复制链接
    @State private var recognized: ShareRef?
    @FocusState private var linkFocused: Bool

    private var currentFid: String {
        levels.last?.id ?? "0"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        inputCard
                        if let errorText = errorText { errorCard(errorText) }
                        if let recognized = recognized { recognizedCard(recognized) }
                        if share != nil { shareCard }
                        if !entries.isEmpty { fileList }
                        if share != nil && entries.isEmpty && !busy { emptyCard }
                        hintCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)

                if let toast = toast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background((toastIsError ? Theme.danger : Theme.ink).opacity(0.93))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .padding(.horizontal, 24)
                            .padding(.bottom, 30)
                    }
                }
            }
            .navigationTitle("鸽子下载")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { consumeInbox() }
            .onChange(of: inbox.nonce) { _ in consumeInbox() }
            .sheet(isPresented: $showLogin) {
                if loginPan == .xunlei {
                    XunleiLoginSheet { cred in
                        XunleiAPI.shared.saveCredential(cred)
                        if linkText.isEmpty {
                            showToast("已保存迅雷登录，再点一次解析即可", isError: false)
                        } else {
                            showToast("已登录迅雷，正在重新解析…", isError: false)
                            analyze()
                        }
                    }
                } else {
                    LoginSheet(pan: loginPan == .uc ? .uc : .quark) { cookie in
                        PanAPI.shared.saveCookie(cookie)
                        if linkText.isEmpty {
                            showToast("已保存登录 Cookie，再点一次下载即可", isError: false)
                        } else {
                            showToast("已登录，正在用账号重新解析…", isError: false)
                            analyze()
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("登录夸克") { loginPan = .quark; showLogin = true }
                        Button("登录 UC") { loginPan = .uc; showLogin = true }
                        Button("登录迅雷") { loginPan = .xunlei; showLogin = true }
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { linkFocused = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if let text = UIPasteboard.general.string, !text.isEmpty {
                            linkText = text
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                }
            }
        }
    }

    // MARK: 输入卡

    private var inputCard: some View {
        CardBox {
            VStack(alignment: .leading, spacing: 10) {
                Text("粘贴夸克 / UC / 迅雷 / 阿里分享链接")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)

                TextEditor(text: $linkText)
                    .focused($linkFocused)
                    .frame(height: 74)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Theme.bg)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Theme.line, lineWidth: 0.5)
                    )

                HStack(spacing: 10) {
                    Text("整段分享文案也能直接粘，提取码自动识别（阿里下载接入中）")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink3)
                    Spacer(minLength: 0)
                    if busy {
                        ProgressView().scaleEffect(0.8)
                    }
                    PillButton(text: busy ? "解析中" : "解析") {
                        analyze()
                    }
                }
            }
        }
    }

    private func errorCard(_ text: String) -> some View {
        CardBox {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.gold)
                    .font(.system(size: 14))
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    private func recognizedCard(_ ref: ShareRef) -> some View {
        CardBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(ref.pan.shortTitle)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(hex: ref.pan.accent))
                        .clipShape(Capsule())
                    Text("已识别\(ref.pan.title)链接，下载接入中")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                }
                Text(ref.raw)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(2)
                HStack(spacing: 10) {
                    if !ref.passcode.isEmpty {
                        Text("提取码 \(ref.passcode)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.ink3)
                    }
                    Spacer(minLength: 0)
                    PillButton(text: "复制链接", filled: false) {
                        var text = ref.raw
                        if !ref.passcode.isEmpty
                            && text.range(of: "[?&]pwd=", options: .regularExpression) == nil {
                            text += "\n提取码：\(ref.passcode)"
                        }
                        UIPasteboard.general.string = text
                        showToast("已复制，去\(ref.pan.title) App 打开即可", isError: false)
                    }
                }
            }
        }
    }

    // MARK: 分享信息

    private var shareCard: some View {
        CardBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(share?.pan.shortTitle ?? "")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(hex: share?.pan.accent ?? 0x0F766E))
                        .clipShape(Capsule())
                    Text(shareTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }

                HStack(spacing: 6) {
                    Text("共 \(totalCount) 项")
                    if let pass = share?.passcode, !pass.isEmpty {
                        Text("·")
                        Text("提取码 \(pass)")
                    }
                    if !levels.isEmpty {
                        Text("·")
                        Text(levels.map { $0.name }.joined(separator: " / "))
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.ink3)

                if !levels.isEmpty {
                    Button {
                        goUp()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                            Text("返回上一级")
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(Theme.brand)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: 文件列表

    private var fileList: some View {
        CardBox {
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    row(entry)
                    if index != entries.count - 1 {
                        Divider().overlay(Theme.line)
                    }
                }
                if entries.count < totalCount {
                    Divider().overlay(Theme.line)
                    Button {
                        loadMore()
                    } label: {
                        HStack {
                            Spacer()
                            if loadingMore {
                                ProgressView().scaleEffect(0.8)
                            } else {
                                Text("加载更多（已 \(entries.count) / \(totalCount)）")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.brand)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func row(_ entry: CloudEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.isDir ? "folder.fill" : icon(entry.name))
                .font(.system(size: 16))
                .foregroundStyle(entry.isDir ? Theme.gold : Theme.brand)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                Text(entry.isDir ? "文件夹" : ByteText.string(entry.size))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink3)
            }

            Spacer(minLength: 6)

            if entry.isDir {
                Button {
                    open(entry)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.ink3)
                        .padding(.vertical, 8)
                        .padding(.leading, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if downloading.contains(entry.id) {
                ProgressView().scaleEffect(0.7)
            } else {
                Button {
                    download(entry)
                } label: {
                    Text("下载")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.brand)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Theme.brandSoft)
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 9)
    }

    private func icon(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if ["mp4", "mkv", "mov", "avi", "rmvb", "flv", "ts", "m4v", "webm"].contains(ext) { return "play.rectangle.fill" }
        if ["jpg", "jpeg", "png", "gif", "heic", "webp", "bmp"].contains(ext) { return "photo.fill" }
        if ["mp3", "flac", "m4a", "wav", "aac", "ogg"].contains(ext) { return "music.note" }
        if ["zip", "rar", "7z", "tar", "gz"].contains(ext) { return "archivebox.fill" }
        if ext == "pdf" { return "doc.richtext.fill" }
        return "doc.fill"
    }

    private var emptyCard: some View {
        CardBox {
            HStack(spacing: 8) {
                if busy { ProgressView().scaleEffect(0.8) }
                Text(busy ? "正在读取目录" : "这个目录是空的")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink3)
                Spacer(minLength: 0)
            }
        }
    }

    private var hintCard: some View {
        CardBox("说明") {
            VStack(alignment: .leading, spacing: 6) {
                line("· 支持夸克、UC、迅雷的分享链接，整段文案带提取码也能直接识别；阿里下载接入中，识别后可复制链接。")
                line("· 夸克 / UC 免转存直接取直链；压缩包、视频这类文件需要登录（游客只能直连单张图片）。")
                line("· 迅雷取直链要先转存到你网盘的 GeZi 文件夹，下载完自动清理；需要先登录迅雷。")
                line("· 点左上角头像可在 App 内登录对应网盘账号，登录后取直链不再受限。")
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.ink3)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 动作

    /// 搜索页传来的分享链接（含提取码）：填进输入框并直接解析
    private func consumeInbox() {
        guard let text = inbox.consume(), !text.isEmpty else { return }
        linkText = text
        analyze()
    }

    private func analyze() {
        linkFocused = false
        errorText = nil
        toast = nil
        recognized = nil
        guard let ref = PanAPI.shared.parseShare(linkText) else {
            errorText = "没认出这是哪家的分享链接，请贴含 /s/… 的完整链接（夸克 / UC / 迅雷 / 阿里）"
            return
        }
        if ref.pan == .aliyun {
            recognized = ref
            return
        }
        guard ref.pan.isSupported else {
            errorText = "\(ref.pan.title) 下载接入中，先复制链接去对应 App 打开"
            recognized = ref
            return
        }
        if ref.pan == .xunlei && !XunleiAPI.shared.isLoggedIn {
            errorText = "迅雷云盘需要先登录，正在打开登录页…"
            loginPan = .xunlei
            showLogin = true
            return
        }
        busy = true
        Task {
            do {
                let (token, result) = try await loadPage(ref: ref, fid: "0", page: 1)
                await MainActor.run {
                    share = ref
                    stoken = token
                    shareTitle = result.title
                    levels = []
                    entries = result.entries
                    totalCount = result.total
                    page = 1
                    busy = false
                }
            } catch {
                await MainActor.run {
                    errorText = error.localizedDescription
                    busy = false
                    if error.localizedDescription.contains("登录") {
                        loginPan = ref.pan == .xunlei ? .xunlei
                            : (ref.pan == .uc ? .uc : .quark)
                        showLogin = true
                    }
                }
            }
        }
    }

    private func open(_ entry: CloudEntry) {
        guard let ref = share else { return }
        levels.append(DirLevel(id: entry.id, name: entry.name))
        loadFirstPage(ref: ref, fid: entry.id)
    }

    private func goUp() {
        guard let ref = share, !levels.isEmpty else { return }
        levels.removeLast()
        loadFirstPage(ref: ref, fid: currentFid)
    }

    /// 按网盘分派列目录：迅雷走 XunleiAPI（无 stoken），夸克/UC 走 PanAPI
    private func loadPage(ref: ShareRef, fid: String, page: Int)
        async throws -> (String, PanAPI.PageResult) {
        if ref.pan == .xunlei {
            let result = try await XunleiAPI.shared.listShare(ref: ref, parentFid: fid)
            return ("", result)
        }
        let token = try await PanAPI.shared.stoken(for: ref)
        let result = try await PanAPI.shared.listPage(
            ref: ref, stoken: token, dirFid: fid, page: page)
        return (token, result)
    }

    private func loadFirstPage(ref: ShareRef, fid: String) {
        busy = true
        errorText = nil
        Task {
            do {
                let (token, result) = try await loadPage(ref: ref, fid: fid, page: 1)
                await MainActor.run {
                    stoken = token
                    entries = result.entries
                    totalCount = result.total
                    page = 1
                    busy = false
                }
            } catch {
                await MainActor.run {
                    errorText = error.localizedDescription
                    busy = false
                    if error.localizedDescription.contains("登录") {
                        loginPan = ref.pan == .xunlei ? .xunlei
                            : (ref.pan == .uc ? .uc : .quark)
                        showLogin = true
                    }
                }
            }
        }
    }

    private func loadMore() {
        guard let ref = share, ref.pan != .xunlei else { return }
        loadingMore = true
        let next = page + 1
        Task {
            do {
                let result = try await PanAPI.shared.listPage(ref: ref, stoken: stoken, dirFid: currentFid, page: next)
                await MainActor.run {
                    entries.append(contentsOf: result.entries)
                    page = next
                    totalCount = result.total
                    loadingMore = false
                }
            } catch {
                await MainActor.run {
                    errorText = error.localizedDescription
                    loadingMore = false
                }
            }
        }
    }

    private func download(_ entry: CloudEntry) {
        linkFocused = false
        guard let ref = share else { return }
        guard !downloading.contains(entry.id) else { return }
        downloading.append(entry.id)
        showToast("正在获取直链…", isError: false)

        Task {
            do {
                let (info, storedId) = try await fetchInfo(ref: ref, entry: entry)
                _ = try await center.create(info: info, ref: ref, storedId: storedId)
                await MainActor.run {
                    downloading.removeAll { $0 == entry.id }
                    showToast("已加入下载：\(entry.name)", isError: false)
                }
            } catch {
                await MainActor.run {
                    downloading.removeAll { $0 == entry.id }
                    let text = error.localizedDescription
                    showToast("下载失败：" + text, isError: true)
                    if text.contains("登录") {
                        loginPan = ref.pan == .xunlei ? .xunlei
                            : (ref.pan == .uc ? .uc : .quark)
                        showLogin = true
                    }
                }
            }
        }
    }

    /// 取直链。登录态刚换上时，旧的 stoken 是游客身份的，服务端会直接 400/401，
    /// 这里自动换一次新 stoken 再试，用户不用回退重解析。
    private func fetchInfo(ref: ShareRef, entry: CloudEntry)
        async throws -> (PanAPI.DownloadInfo, String?) {
        if ref.pan == .xunlei {
            let fetched = try await XunleiAPI.shared.downloadInfo(ref: ref, entry: entry)
            return (fetched.info, fetched.storedId)
        }
        do {
            let info = try await PanAPI.shared.downloadInfo(
                ref: ref, stoken: stoken, entry: entry)
            return (info, nil)
        } catch {
            let text = error.localizedDescription
            let retriable = text.contains("400") || text.contains("401") || text.contains("412")
                || text.contains("登录") || text.contains("拦截") || text.contains("token")
            guard retriable else { throw error }

            // 换了账号身份后：stoken 要换新，分享里每个文件的 fids_token 也是跟会话绑的，
            // 拿游客那次列目录的 token 去取链，服务端会直接回「非法token(14001)」。
            // 所以重新列一次当前目录，用新拿到的 token 取链。
            let token = try await PanAPI.shared.stoken(for: ref)
            let result = try await PanAPI.shared.listPage(ref: ref, stoken: token, dirFid: currentFid, page: 1)
            let fresh = result.entries.first(where: { $0.id == entry.id })
                ?? result.entries.first(where: { $0.name == entry.name })
            await MainActor.run {
                stoken = token
                entries = result.entries
                totalCount = result.total
                page = 1
            }
            guard let matched = fresh else {
                throw PanError(message: "这个文件不在当前目录了（可能分享内容变了），请重新解析")
            }
            let info = try await PanAPI.shared.downloadInfo(
                ref: ref, stoken: token, entry: matched)
            return (info, nil)
        }
    }

    private func showToast(_ text: String, isError: Bool) {
        toast = text
        toastIsError = isError
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 5.0 : 2.4)) {
            if toast == text { toast = nil }
        }
    }
}
