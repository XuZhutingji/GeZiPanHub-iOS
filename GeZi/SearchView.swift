import SwiftUI

// MARK: - 搜索 → 解析的衔接
//
// 搜索页点夸克/UC 结果后，把分享链接（含提取码）放进这里，
// RootView 切到「解析」页，ParseView 取走文本直接开始解析。

final class ParseInbox: ObservableObject {
    static let shared = ParseInbox()

    @Published private(set) var nonce = 0
    private var pendingText: String?

    func send(_ text: String) {
        pendingText = text
        nonce += 1
    }

    func consume() -> String? {
        defer { pendingText = nil }
        return pendingText
    }
}

// MARK: - 搜索状态（对齐 PanHub 前端 src/composables/useSearch.ts）

@MainActor
final class PanSearchModel: ObservableObject {
    @Published var loading = false
    @Published var deepLoading = false
    @Published var paused = false
    @Published var errorText: String?
    @Published var searched = false
    @Published var merged: PanHubMerged = [:]
    @Published var total = 0
    @Published var awaitingFirstChunk = false
    @Published var diagnostics: PanHubSearchDiagnostics?

    private var task: Task<Void, Never>?
    /// 搜索序号（对齐 useSearch.ts 的 searchSeq）：旧请求被取消后
    /// 迟到的回调不得覆盖新一轮状态
    private var generation = 0
    private var completedTaskGidx: Set<Int> = []
    private var keyword = ""
    private var cat = ""

    var hasResults: Bool { total > 0 }
    var orderedTypes: [String] { PanHubPlatform.orderedTypes(merged) }

    func search(keyword rawKeyword: String, cat rawCat: String) {
        let keyword = rawKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            errorText = "请输入搜索关键词"
            return
        }
        self.keyword = keyword
        self.cat = rawCat
        diagnostics = nil
        completedTaskGidx = []
        paused = false
        run(initialMerged: [:], initialTotal: 0, maxResults: nil, deep: false)
    }

    /// 「继续搜索」：回传已完成任务索引 + 已有结果数，服务端只跑未搜过的任务
    func continueSearch() {
        guard paused, searched, !loading, !deepLoading else { return }
        paused = false
        run(initialMerged: merged,
            initialTotal: total,
            maxResults: total + PanHubClient.maxResultsPerRound,
            deep: true)
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        loading = false
        deepLoading = false
        awaitingFirstChunk = false
    }

    private func run(initialMerged: PanHubMerged, initialTotal: Int,
                     maxResults: Int?, deep: Bool) {
        task?.cancel()
        generation += 1
        let gen = generation
        errorText = nil
        searched = true
        if deep {
            deepLoading = true
        } else {
            loading = true
            awaitingFirstChunk = true
        }
        let keyword = self.keyword
        let cat = self.cat
        let skip = Array(completedTaskGidx).sorted()

        task = Task { [weak self] in
            guard let self = self else { return }
            do {
                let outcome = try await PanHubClient.shared.search(
                    keyword: keyword,
                    cat: cat,
                    skipTasks: skip,
                    initialTotal: initialTotal,
                    maxResults: maxResults,
                    initialMerged: initialMerged,
                    onChunk: { [weak self] merged in
                    Task { @MainActor [weak self] in
                        guard let self = self, self.generation == gen else { return }
                        self.merged = merged
                        self.total = PanHubClient.count(merged)
                        self.awaitingFirstChunk = false
                    }
                    },
                    onDiagnostics: { [weak self] diag in
                    Task { @MainActor [weak self] in
                        guard let self = self, self.generation == gen else { return }
                        self.diagnostics = diag
                    }
                    })
                if Task.isCancelled || generation != gen { return }
                merged = outcome.merged
                total = PanHubClient.count(outcome.merged)
                for index in outcome.completedIndices {
                    completedTaskGidx.insert(index)
                }
                // 服务端因达到上限停止剩余任务 → 展示「继续搜索」
                paused = outcome.reachedLimit
            } catch is CancellationError {
                // 主动取消（新搜索/离开）不算失败
            } catch let error as PanHubError {
                if !Task.isCancelled && generation == gen {
                    errorText = error.localizedDescription
                    if case .authRequired = error {
                        NotificationCenter.default.post(name: .panHubAuthRequired, object: nil)
                    }
                }
            } catch {
                if !Task.isCancelled && generation == gen {
                    errorText = "网络异常，搜索中断，请重试"
                }
            }
            if generation == gen {
                loading = false
                deepLoading = false
                awaitingFirstChunk = false
            }
        }
    }
}

extension Notification.Name {
    static let panHubAuthRequired = Notification.Name("gezi.panhub.authRequired")
}

// MARK: - 搜索页

struct SearchView: View {
    @StateObject private var model = PanSearchModel()
    @State private var keyword = ""
    @State private var cat = ""
    @State private var showLogin = false
    @State private var loggedIn = PanHubTokenStore.isLoggedIn
    @State private var resolvingId: String?
    @State private var toast: String?
    @State private var toastIsError = false
    @State private var expandedTypes: Set<String> = []
    /// 登录后要自动重试的那条结果（对齐 useTransfer 的 401 自动续跑）
    @State private var pendingRetry: (platform: String, item: PanHubLink)?
    @FocusState private var keywordFocused: Bool

    private let initialVisible = 8

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        searchCard
                        if let errorText = model.errorText { errorCard(errorText) }
                        if model.awaitingFirstChunk {
                            loadingCard("正在搜索…")
                        } else if model.searched && !model.hasResults && !model.loading {
                            emptyCard
                        }
                        if let diag = model.diagnostics,
                           !model.loading, !model.deepLoading,
                           model.errorText != nil || (model.searched && !model.hasResults) {
                            diagnosticsCard(diag)
                        }
                        ForEach(model.orderedTypes, id: \.self) { type in
                            groupCard(type)
                        }
                        if model.loading && model.hasResults {
                            loadingCard("还在继续搜索，结果会陆续出现…")
                        }
                        if model.paused {
                            continueCard
                        }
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
            .navigationTitle("网盘搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { keywordFocused = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if loggedIn {
                            Button("重新登录 PanHub") { showLogin = true }
                            Button("退出登录", role: .destructive) {
                                PanHubTokenStore.clear()
                                loggedIn = false
                                showToast("已退出 PanHub 登录", isError: false)
                            }
                        } else {
                            Button("登录 PanHub") { showLogin = true }
                        }
                    } label: {
                        Image(systemName: loggedIn ? "person.crop.circle.fill" : "person.crop.circle")
                    }
                }
            }
            .sheet(isPresented: $showLogin) {
                PanHubLoginSheet {
                    loggedIn = true
                    showToast("PanHub 已登录", isError: false)
                    if let pending = pendingRetry {
                        pendingRetry = nil
                        act(platform: pending.platform, item: pending.item)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .panHubAuthRequired)) { _ in
                // 搜索返回 401：登录态失效，吊起登录（对齐 HomeView 的 handleAuthRequired）
                loggedIn = false
                showLogin = true
            }
            .onAppear {
                loggedIn = PanHubTokenStore.isLoggedIn
            }
        }
    }

    // MARK: 搜索卡

    private var searchCard: some View {
        CardBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink3)
                    TextField("搜电影、剧集、资料…", text: $keyword)
                        .focused($keywordFocused)
                        .font(.system(size: 15))
                        .submitLabel(.search)
                        .onSubmit { submit() }
                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Theme.ink3)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.bg)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Theme.line, lineWidth: 0.5)
                )

                HStack(spacing: 10) {
                    Menu {
                        ForEach(PanHubPlatform.searchCats, id: \.value) { option in
                            Button {
                                cat = option.value
                            } label: {
                                if cat == option.value {
                                    Label(option.label, systemImage: "checkmark")
                                } else {
                                    Text(option.label)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(PanHubPlatform.searchCats.first { $0.value == cat }?.label ?? "全部网盘")
                                .font(.system(size: 12.5, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(Theme.brand)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Theme.brandSoft)
                        .clipShape(Capsule())
                    }

                    Text(loggedIn ? "PanHub 已登录" : "未登录可搜，获取链接需登录")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink3)

                    Spacer(minLength: 0)

                    if model.loading || model.deepLoading {
                        ProgressView().scaleEffect(0.8)
                    }
                    PillButton(text: model.loading ? "搜索中" : "搜索") {
                        submit()
                    }
                }
            }
        }
    }

    private func submit() {
        keywordFocused = false
        expandedTypes = []
        model.search(keyword: keyword, cat: cat)
    }

    // MARK: 状态卡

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

    private func loadingCard(_ text: String) -> some View {
        CardBox {
            HStack(spacing: 8) {
                ProgressView().scaleEffect(0.8)
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink3)
                Spacer(minLength: 0)
            }
        }
    }

    private var emptyCard: some View {
        CardBox {
            HStack(spacing: 8) {
                Image(systemName: "tray")
                    .foregroundStyle(Theme.ink3)
                Text("没搜到相关资源，换个关键词试试")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink3)
                Spacer(minLength: 0)
            }
        }
    }

    private func diagnosticsCard(_ diag: PanHubSearchDiagnostics) -> some View {
        CardBox("搜索诊断（截图发我看这个）") {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(diag.lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var continueCard: some View {
        CardBox {
            HStack(spacing: 10) {
                Text("已找到 \(model.total) 个资源，还有更多没搜完")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink2)
                Spacer(minLength: 0)
                if model.deepLoading {
                    ProgressView().scaleEffect(0.8)
                }
                PillButton(text: model.deepLoading ? "搜索中" : "继续搜索", filled: false) {
                    model.continueSearch()
                }
            }
        }
    }

    private var hintCard: some View {
        CardBox("说明") {
            VStack(alignment: .leading, spacing: 6) {
                line("· 搜索由 PanHub 聚合提供，夸克 / UC / 迅雷结果点「解析下载」直接进解析页下载。")
                line("· 阿里云盘下载还在接入中，现阶段点「复制链接」拿到口令后去对应 App 打开。")
                line("· 获取链接需要登录 PanHub（微信关注公众号 + 验证码），点右上角头像登录。")
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.ink3)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 结果分组

    private func groupCard(_ type: String) -> some View {
        let platform = PanHubPlatform.of(type)
        let items = PanHubClient.sorted(model.merged[type] ?? [])
        let expanded = expandedTypes.contains(type)
        let visible = expanded ? items : Array(items.prefix(initialVisible))

        return CardBox {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(platform.name)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(hex: platform.colorHex))
                        .clipShape(Capsule())
                    Text("\(items.count) 个资源")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink3)
                    if case .copyOnly(let reason) = PanHubAction.of(platform: type),
                       let reason = reason {
                        Text(reason)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.gold)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 6)

                ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
                    row(platform: type, item: item)
                    if index != visible.count - 1 {
                        Divider().overlay(Theme.line)
                    }
                }

                if items.count > initialVisible {
                    Divider().overlay(Theme.line)
                    Button {
                        if expanded {
                            expandedTypes.remove(type)
                        } else {
                            expandedTypes.insert(type)
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(expanded ? "收起" : "显示更多（共 \(items.count) 个）")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.brand)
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

    private func row(platform type: String, item: PanHubLink) -> some View {
        let action = PanHubAction.of(platform: type)
        let resolving = resolvingId == item.id

        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Text(Self.formatDate(item.datetime) ?? "时间未知")
                    if let password = item.password, !password.isEmpty {
                        Text("提取码 \(password)")
                    }
                    if let fallback = item.matchFallback, !fallback.isEmpty {
                        Text("由「\(fallback)」召回")
                            .lineLimit(1)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.ink3)
            }

            Spacer(minLength: 6)

            if resolving {
                ProgressView().scaleEffect(0.7)
                    .padding(.top, 4)
            } else {
                Button {
                    act(platform: type, item: item)
                } label: {
                    Text(action.buttonTitle)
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
        .contentShape(Rectangle())
        .onTapGesture {
            if !resolving { act(platform: type, item: item) }
        }
    }

    private static func formatDate(_ raw: String?) -> String? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = parser.date(from: raw)
        if date == nil {
            parser.formatOptions = [.withInternetDateTime]
            date = parser.date(from: raw)
        }
        guard let date = date else {
            // 服务端也可能直接下发 "yyyy-MM-dd HH:mm:ss" 形态，原样展示前 16 位
            return raw.count >= 16 ? String(raw.prefix(16)) : raw
        }
        let out = DateFormatter()
        out.dateFormat = "yyyy-MM-dd HH:mm"
        return out.string(from: date)
    }

    // MARK: 动作

    private func act(platform type: String, item: PanHubLink) {
        keywordFocused = false
        guard resolvingId == nil else {
            showToast("正在获取其他资源，请稍候", isError: false)
            return
        }
        resolvingId = item.id
        let action = PanHubAction.of(platform: type)

        Task {
            do {
                let resolved = try await PanHubClient.shared.resolve(item)
                await MainActor.run {
                    resolvingId = nil
                    if let notice = resolved.notice {
                        showToast(notice, isError: false)
                    }
                    switch action {
                    case .parseDownload:
                        ParseInbox.shared.send(PanHubClient.parseText(resolved))
                    case .copyOnly:
                        UIPasteboard.general.string = PanHubClient.shareText(resolved)
                        showToast("已复制口令，打开对应网盘 App 即可获取", isError: false)
                    }
                }
            } catch let error as PanHubError {
                await MainActor.run {
                    resolvingId = nil
                    if case .authRequired = error {
                        // 401 自动续跑：先登录，登录成功后自动重试本次获取
                        loggedIn = false
                        pendingRetry = (platform: type, item: item)
                        showLogin = true
                    } else {
                        showToast(error.localizedDescription, isError: true)
                    }
                }
            } catch {
                await MainActor.run {
                    resolvingId = nil
                    showToast("获取失败，网络异常请重试", isError: true)
                }
            }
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
