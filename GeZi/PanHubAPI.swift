import Foundation
import Security

// MARK: - PanHub 聚合搜索接入
//
// 协议依据 PanHub 开源前端（PolyForm Noncommercial，见 README 许可说明）：
// - src/config.ts        API_BASE 写死官方服务 https://panhub.shenzjd.com/api
// - src/composables/useSearch.ts   搜索只有一条 SSE 通道 GET /api/search.stream
// - src/composables/useTransfer.ts 已接入转存的盘型直链被服务端剥离、只下发 tid，
//                                  必须 POST /api/transfer 换回分享链接；401 即登录卡点
// - src/api/auth.ts      wx-auth 登录成功后 token 写进当前域名 Cookie `wxauth-token`
//                                  （JS 写入、非 HttpOnly），跨站时以 Authorization: Bearer 携带
// - src/types.ts         MergedLink / merged_by_type 结果结构
// - src/config/platforms.ts 平台名与配色、类别搜索 slug
// - src/utils/merge.ts   按 tid||url 去重合并
// - src/utils/driverPriority.ts 分组排序档位
// - src/utils/shareText.ts 各盘官方口令格式
//
// 本文件是按上述协议用 Swift 原生重写的客户端，不含 PanHub 前端代码。
//
// 匿名票据（x-anon-ticket）是搜索能拿到真实结果的门票：实测不带票据调
// search.stream，服务端只回「资源已被保护，请在微信小程序内搜索」的占位
// 结果（pluginCount 0）；带上票据才回真实结果。票据走 wx-auth 官方流程
// 申请（POST https://wx-auth.shenzjd.com/api/auth/anon，body
// {"aud":"panhub.shenzjd.com"}，与网页 SDK 的 getOrCreateAnonTicket 同一条
// 通道），缓存到过期前复用；搜索带 x-anon-ticket 头，transfer 的 payload
// 带 at 字段（对齐 useSearch.ts / useTransfer.ts）。所有请求带 iPhone
// Safari UA 与 Referer，否则会被服务端 bot 拦截（403 bot forbidden）。
// 登录后另带 Bearer 识别身份（获取链接的登录卡点不变）。

enum PanHubError: LocalizedError {
    case authRequired
    case rateLimited
    case message(String)

    var errorDescription: String? {
        switch self {
        case .authRequired:
            return "需要先登录 PanHub（微信关注公众号 + 验证码）"
        case .rateLimited:
            return "搜索太频繁或今日额度已用完，登录后可继续搜索"
        case .message(let text):
            return text
        }
    }
}

// MARK: - 数据模型（对齐 src/types.ts 的 MergedLink）

struct PanHubLink: Decodable, Identifiable, Equatable {
    var url: String
    var password: String?
    var note: String?
    var datetime: String?
    var source: String?
    /// 转存标识：有 tid 说明直链已被服务端剥离（url 为空串），
    /// 必须调 POST /api/transfer 换回分享链接。
    var tid: String?
    var score: Double?
    var matchLevel: Int?
    var matchFallback: String?

    var id: String { tid ?? url }

    enum CodingKeys: String, CodingKey {
        case url, password, note, datetime, source, tid, score, matchLevel, matchFallback
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        url = (try? box.decodeIfPresent(String.self, forKey: .url)) ?? ""
        password = try? box.decodeIfPresent(String.self, forKey: .password)
        note = try? box.decodeIfPresent(String.self, forKey: .note)
        datetime = try? box.decodeIfPresent(String.self, forKey: .datetime)
        source = try? box.decodeIfPresent(String.self, forKey: .source)
        tid = try? box.decodeIfPresent(String.self, forKey: .tid)
        score = try? box.decodeIfPresent(Double.self, forKey: .score)
        matchLevel = try? box.decodeIfPresent(Int.self, forKey: .matchLevel)
        matchFallback = try? box.decodeIfPresent(String.self, forKey: .matchFallback)
    }

    var title: String {
        let text = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "网盘资源" : text
    }
}

/// 按网盘类型分组的结果集（merged_by_type）
typealias PanHubMerged = [String: [PanHubLink]]

// MARK: - 平台信息（对齐 src/config/platforms.ts）

struct PanHubPlatform {
    var name: String
    var colorHex: UInt32

    static let table: [String: PanHubPlatform] = [
        "aliyun": PanHubPlatform(name: "阿里云盘", colorHex: 0x7C3AED),
        "quark": PanHubPlatform(name: "夸克网盘", colorHex: 0x6366F1),
        "baidu": PanHubPlatform(name: "百度网盘", colorHex: 0x2563EB),
        "115": PanHubPlatform(name: "115网盘", colorHex: 0xF59E0B),
        "xunlei": PanHubPlatform(name: "迅雷云盘", colorHex: 0xFBBF24),
        "uc": PanHubPlatform(name: "UC网盘", colorHex: 0xEF4444),
        "tianyi": PanHubPlatform(name: "天翼云盘", colorHex: 0xEC4899),
        "123": PanHubPlatform(name: "123网盘", colorHex: 0x10B981),
        "mobile": PanHubPlatform(name: "移动云盘", colorHex: 0x0EA5E9),
        "others": PanHubPlatform(name: "其他网盘", colorHex: 0x6B7280),
        "magnet": PanHubPlatform(name: "磁力链接", colorHex: 0x22C55E),
        "gutenberg": PanHubPlatform(name: "古登堡计划", colorHex: 0x8B6F47),
        "wikisource": PanHubPlatform(name: "维基文库", colorHex: 0x0F766E),
        "wikibooks": PanHubPlatform(name: "维基教科书", colorHex: 0x0369A1),
        "openlibrary": PanHubPlatform(name: "开放图书馆", colorHex: 0xD97706),
        "doaj": PanHubPlatform(name: "DOAJ 开放期刊", colorHex: 0xEA580C),
        "doab": PanHubPlatform(name: "DOAB 开放专著", colorHex: 0x1B75BB),
    ]

    static func of(_ type: String) -> PanHubPlatform {
        table[type] ?? PanHubPlatform(name: type, colorHex: 0x9CA3AF)
    }

    struct SearchCat: Identifiable {
        var value: String
        var label: String
        var id: String { value }
    }

    /// 类别搜索下拉项（slug 与后端 cat 参数一致）
    static let searchCats: [SearchCat] = [
        SearchCat(value: "", label: "全部网盘"),
        SearchCat(value: "quark", label: "夸克网盘"),
        SearchCat(value: "baidu", label: "百度网盘"),
        SearchCat(value: "xunlei", label: "迅雷网盘"),
        SearchCat(value: "uc", label: "UC网盘"),
        SearchCat(value: "mobile", label: "移动网盘"),
        SearchCat(value: "tianyi", label: "天翼网盘"),
        SearchCat(value: "aliyun", label: "阿里网盘"),
        SearchCat(value: "115", label: "115网盘"),
        SearchCat(value: "123", label: "123网盘"),
    ]

    /// 分组排序档位（对齐 src/utils/driverPriority.ts）：
    /// 第一档接了转存且可用的夸克/百度/迅雷/UC，第二档其余盘，
    /// 第三档低活平台（天翼/阿里/移动）沉底；同档按结果数降序。
    static func orderedTypes(_ merged: PanHubMerged) -> [String] {
        let transferDrivers: Set<String> = ["quark", "baidu", "xunlei", "uc", "mobile"]
        let lowQuality: Set<String> = ["tianyi", "aliyun", "mobile"]
        func tier(_ type: String) -> Int {
            if lowQuality.contains(type) { return 2 }
            return transferDrivers.contains(type) ? 0 : 1
        }
        return merged.keys
            .filter { !(merged[$0] ?? []).isEmpty }
            .sorted { a, b in
                if tier(a) != tier(b) { return tier(a) < tier(b) }
                let diff = (merged[b]?.count ?? 0) - (merged[a]?.count ?? 0)
                if diff != 0 { return diff > 0 }
                return a < b
            }
    }
}

// MARK: - 点击一条结果做什么
//
// 阿里下载接入时只改这里的映射：把 aliyun 从 .copyOnly 切到
// .parseDownload，搜索页与解析页的衔接不用动。

enum PanHubAction {
    /// 换回分享链接后直接喂给解析流程（夸克 / UC / 迅雷已打通）
    case parseDownload
    /// 先只能复制链接；reason 会显示在按钮旁（如「下载接入中」）
    case copyOnly(reason: String?)

    static func of(platform type: String) -> PanHubAction {
        switch type {
        case "quark", "uc", "xunlei":
            return .parseDownload
        case "aliyun":
            return .copyOnly(reason: "下载接入中")
        default:
            return .copyOnly(reason: nil)
        }
    }

    var buttonTitle: String {
        switch self {
        case .parseDownload: return "解析下载"
        case .copyOnly: return "复制链接"
        }
    }
}

// MARK: - token 存储（Keychain 优先）

enum PanHubTokenStore {
    private static let service = "com.example.gezi.panhub"
    private static let account = "wxauth-token"
    private static let fallbackKey = "gezi.panhub.token"

    static var token: String? {
        if let text = keychainRead(), !text.isEmpty { return text }
        let fallback = UserDefaults.standard.string(forKey: fallbackKey) ?? ""
        return fallback.isEmpty ? nil : fallback
    }

    static var isLoggedIn: Bool { token != nil }

    static func save(_ text: String) {
        // Keychain 写失败（极少数签名环境）时退回 UserDefaults，
        // 与本 App 现有夸克 Cookie 的存法一致，保证登录态不丢。
        if keychainWrite(text) {
            UserDefaults.standard.removeObject(forKey: fallbackKey)
        } else {
            UserDefaults.standard.set(text, forKey: fallbackKey)
        }
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: fallbackKey)
    }

    private static func keychainRead() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func keychainWrite(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }
}

// MARK: - 匿名票据存储（非登录凭证，UserDefaults 即可）

enum PanHubAnonStore {
    private static let ticketKey = "gezi.panhub.anonTicket"
    private static let expKey = "gezi.panhub.anonExp"

    /// 未过期（留 60 秒余量）的缓存票据；过期或没有返回 nil。
    static var cached: String? {
        let exp = UserDefaults.standard.double(forKey: expKey)
        guard exp > Date().timeIntervalSince1970 + 60 else { return nil }
        let ticket = UserDefaults.standard.string(forKey: ticketKey) ?? ""
        return ticket.isEmpty ? nil : ticket
    }

    static func save(ticket: String, expiresIn: TimeInterval) {
        UserDefaults.standard.set(ticket, forKey: ticketKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970 + expiresIn, forKey: expKey)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: ticketKey)
        UserDefaults.standard.removeObject(forKey: expKey)
    }
}

// MARK: - 客户端

final class PanHubClient {

    static let shared = PanHubClient()

    /// 官方服务地址（src/config.ts 写死，换地址绕不过登录校验）
    static let apiBase = "https://panhub.shenzjd.com/api"
    static let siteURL = URL(string: "https://panhub.shenzjd.com/")!
    /// wx-auth 公共登录服务（src/config.ts 的 WX_AUTH_API_BASE），匿名票据也从这里签发
    static let wxAuthBase = "https://wx-auth.shenzjd.com"
    /// 无浏览器 UA 会被服务端判 bot 直接 403，统一伪装 iPhone Safari
    static let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"

    /// 每轮搜索的累计结果上限（与后端默认一致，达到后出现「继续搜索」）
    static let maxResultsPerRound = 90

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        // SSE 长连接：资源超时要放宽，服务端逐批推送最慢一批约数秒
        config.timeoutIntervalForResource = 180
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        session = URLSession(configuration: config)
    }

    private func applyAuth(_ req: inout URLRequest) {
        // 认证只靠 Authorization 头（src/api/client.ts 两条硬约束之一）
        if let token = PanHubTokenStore.token {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }

    /// 所有 PanHub / wx-auth 请求的公共头：浏览器 UA + 来源站，
    /// 缺了会被 bot 拦截（403 bot forbidden）。
    private func applyBrowserHeaders(_ req: inout URLRequest) {
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://panhub.shenzjd.com/", forHTTPHeaderField: "Referer")
        req.setValue("https://panhub.shenzjd.com", forHTTPHeaderField: "Origin")
        req.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
    }

    // MARK: 匿名票据

    private struct AnonResponse: Decodable {
        var ticket: String?
        var expiresIn: Double?
    }

    /// 取匿名票据：缓存未过期直接复用；force 时先清缓存再申请新票。
    /// 申请失败返回 nil（搜索仍会发出，占位结果会被识别并提示登录）。
    func anonTicket(forceRefresh: Bool = false) async -> String? {
        if forceRefresh { PanHubAnonStore.clear() }
        if let cached = PanHubAnonStore.cached { return cached }

        var req = URLRequest(url: URL(string: Self.wxAuthBase + "/api/auth/anon")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        applyBrowserHeaders(&req)
        req.httpBody = try? JSONSerialization.data(
            withJSONObject: ["aud": "panhub.shenzjd.com"], options: [])

        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let resp = try? JSONDecoder().decode(AnonResponse.self, from: data),
              let ticket = resp.ticket, !ticket.isEmpty else {
            return nil
        }
        PanHubAnonStore.save(ticket: ticket, expiresIn: resp.expiresIn ?? 3600)
        return ticket
    }

    /// 服务端在无票据/票据失效时下发的占位结果，绝不能当真实结果展示。
    static func isPlaceholder(_ item: PanHubLink) -> Bool {
        (item.note ?? "").contains("资源已被保护")
    }

    /// 剔除占位条目，返回 (干净结果, 是否见过占位)。
    static func stripPlaceholders(_ merged: PanHubMerged) -> (PanHubMerged, Bool) {
        var saw = false
        var out: PanHubMerged = [:]
        for (type, items) in merged {
            let kept = items.filter { item in
                if isPlaceholder(item) { saw = true; return false }
                return true
            }
            if !kept.isEmpty { out[type] = kept }
        }
        return (out, saw)
    }

    // MARK: 搜索（SSE，GET /api/search.stream）

    struct SearchOutcome {
        var merged: PanHubMerged
        var completedIndices: [Int]
        var reachedLimit: Bool
    }

    private struct StreamPayload: Decodable {
        var merged: PanHubMerged?
        var completedIndices: [Int]?
        var reachedLimit: Bool?
        var message: String?
    }

    /// 跑一轮流式搜索。chunk 到达即回调 onChunk（已合并去重的结果），
    /// done 后返回最终结果。参数语义对齐 useSearch.ts 的 runStream：
    /// skipTasks 回传已完成任务索引、initialTotal 参与服务端上限判断、
    /// maxResults 为本轮目标总数（首搜不传 = 服务端默认 90）。
    func search(keyword: String,
                cat: String,
                skipTasks: [Int],
                initialTotal: Int,
                maxResults: Int?,
                initialMerged: PanHubMerged,
                onChunk: @escaping (PanHubMerged) -> Void) async throws -> SearchOutcome {
        // 先带缓存票据搜；见到占位结果说明票据失效/没带上，
        // 清缓存换新票重试一次；仍占位则提示登录，绝不展示占位。
        let ticket = await anonTicket()
        let first = try await searchOnce(keyword: keyword, cat: cat,
                                         skipTasks: skipTasks,
                                         initialTotal: initialTotal,
                                         maxResults: maxResults,
                                         initialMerged: initialMerged,
                                         anonTicket: ticket,
                                         onChunk: onChunk)
        if !first.sawPlaceholder { return first.outcome }

        let fresh = await anonTicket(forceRefresh: true)
        if fresh == nil || fresh == ticket {
            throw PanHubError.message("搜索结果被服务端保护了，请点右上角头像登录 PanHub 后再搜")
        }
        let second = try await searchOnce(keyword: keyword, cat: cat,
                                          skipTasks: skipTasks,
                                          initialTotal: initialTotal,
                                          maxResults: maxResults,
                                          initialMerged: initialMerged,
                                          anonTicket: fresh,
                                          onChunk: onChunk)
        if second.sawPlaceholder {
            throw PanHubError.message("搜索结果被服务端保护了，请点右上角头像登录 PanHub 后再搜")
        }
        return second.outcome
    }

    private func searchOnce(keyword: String,
                            cat: String,
                            skipTasks: [Int],
                            initialTotal: Int,
                            maxResults: Int?,
                            initialMerged: PanHubMerged,
                            anonTicket: String?,
                            onChunk: @escaping (PanHubMerged) -> Void)
        async throws -> (outcome: SearchOutcome, sawPlaceholder: Bool) {
        var comps = URLComponents(string: Self.apiBase + "/search.stream")!
        var items = [URLQueryItem(name: "kw", value: keyword)]
        if !cat.isEmpty { items.append(URLQueryItem(name: "cat", value: cat)) }
        if let maxResults = maxResults, maxResults > 0 {
            items.append(URLQueryItem(name: "maxResults", value: "\(maxResults)"))
        }
        if !skipTasks.isEmpty {
            items.append(URLQueryItem(name: "skipTasks",
                                      value: skipTasks.map { "\($0)" }.joined(separator: ",")))
        }
        if initialTotal > 0 {
            items.append(URLQueryItem(name: "initialTotal", value: "\(initialTotal)"))
        }
        comps.queryItems = items
        guard let url = comps.url else { throw PanHubError.message("地址拼装失败") }

        var req = URLRequest(url: url)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyBrowserHeaders(&req)
        if let anonTicket = anonTicket {
            req.setValue(anonTicket, forHTTPHeaderField: "x-anon-ticket")
        }
        applyAuth(&req)

        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw PanHubError.message("网络没有响应")
        }
        if http.statusCode == 401 { throw PanHubError.authRequired }
        if http.statusCode == 429 { throw PanHubError.rateLimited }
        guard http.statusCode == 200 else {
            throw PanHubError.message("搜索服务暂时不可用（\(http.statusCode)），请稍后重试")
        }

        // 首搜时 initialMerged 为空、首个 chunk 直接落地；
        // 「继续搜索」时以已有结果为基底合并（merge.ts 的去重规则）
        var current = initialMerged
        var fresh = initialMerged.isEmpty
        var completed: [Int] = []
        var reachedLimit = false

        var eventName = "message"
        var dataText = ""
        var sawPlaceholder = false

        func flushEvent() throws -> Bool {
            // 返回 true 表示流应结束（done / error）
            defer {
                eventName = "message"
                dataText = ""
            }
            guard !dataText.isEmpty,
                  let data = dataText.data(using: .utf8),
                  let payload = try? JSONDecoder().decode(StreamPayload.self, from: data) else {
                return false
            }
            switch eventName {
            case "chunk":
                if let merged = payload.merged {
                    let (clean, saw) = Self.stripPlaceholders(merged)
                    if saw { sawPlaceholder = true }
                    current = fresh ? clean : Self.merge(current, clean)
                    fresh = false
                    onChunk(current)
                }
                return false
            case "done":
                if let merged = payload.merged {
                    let (clean, saw) = Self.stripPlaceholders(merged)
                    if saw { sawPlaceholder = true }
                    if fresh || !clean.isEmpty {
                        current = fresh ? clean : Self.merge(current, clean)
                    }
                }
                fresh = false
                completed = payload.completedIndices ?? []
                reachedLimit = payload.reachedLimit ?? false
                onChunk(current)
                return true
            case "error":
                throw PanHubError.message(payload.message ?? "搜索异常")
            default:
                return false
            }
        }

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.isEmpty {
                if try flushEvent() { break }
                continue
            }
            if line.hasPrefix("event:") {
                eventName = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                dataText += String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            }
            // 其余行（注释心跳等）忽略，与参考实现一致
        }
        _ = try flushEvent()

        let outcome = SearchOutcome(merged: current,
                                    completedIndices: completed,
                                    reachedLimit: reachedLimit)
        return (outcome, sawPlaceholder)
    }

    /// 按类型合并、按 tid||url 去重（src/utils/merge.ts）
    static func merge(_ target: PanHubMerged, _ incoming: PanHubMerged) -> PanHubMerged {
        var out = target
        for (type, next) in incoming {
            var seen = Set((out[type] ?? []).map { $0.id })
            var mergedArr = out[type] ?? []
            for item in next where !seen.contains(item.id) {
                seen.insert(item.id)
                mergedArr.append(item)
            }
            out[type] = mergedArr
        }
        return out
    }

    static func count(_ merged: PanHubMerged) -> Int {
        merged.values.reduce(0) { $0 + $1.count }
    }

    /// 组内排序：相关性分数降序 → 时间降序（src/types.ts 的 score 说明）
    static func sorted(_ items: [PanHubLink]) -> [PanHubLink] {
        items.sorted { a, b in
            let sa = a.score ?? 0
            let sb = b.score ?? 0
            if sa != sb { return sa > sb }
            return (a.datetime ?? "") > (b.datetime ?? "")
        }
    }

    // MARK: 获取链接（POST /api/transfer）

    struct ResolvedLink {
        var shareURL: String
        var passcode: String
        var name: String
        var driver: String
        /// 服务端未能转存、回退到原始链接时的中性提示（可空）
        var notice: String?
    }

    private struct TransferResponse: Decodable {
        var code: Int
        var data: TransferData?

        struct TransferData: Decodable {
            var share_url: String?
            var passcode: String?
            var name: String?
            var driver: String?
            var dead: Bool?
            var limited: Bool?
            var fallback: Bool?
            var message: String?
        }
    }

    /// 把一条搜索结果换成可用分享链接，分支对齐 useTransfer.ts：
    /// dead → 抛失效原因；limited → 抛限额提示；fallback → 原链接 + 提示；
    /// 成功 → share_url。401 抛 authRequired，由界面吊起登录后重试一次。
    func resolve(_ item: PanHubLink) async throws -> ResolvedLink {
        var req = URLRequest(url: URL(string: Self.apiBase + "/transfer")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyBrowserHeaders(&req)
        applyAuth(&req)

        // 有 tid 走转存；没有 tid 把 url 交给服务端统一交付（不走本地旁路）。
        // payload 带 at 匿名票据（对齐 useTransfer.ts），验签后服务端沉淀绑定。
        var payload: [String: String] = item.tid.map { ["id": $0] }
            ?? ["url": item.url, "name": item.title]
        if let ticket = await anonTicket() {
            payload["at"] = ticket
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw PanHubError.message("网络没有响应")
        }
        if http.statusCode == 401 { throw PanHubError.authRequired }
        if http.statusCode == 429 { throw PanHubError.rateLimited }
        guard http.statusCode == 200,
              let resp = try? JSONDecoder().decode(TransferResponse.self, from: data) else {
            // 兜底：响应里带原链接就交付原链接（useTransfer.ts 的 catch 分支）
            if !item.url.isEmpty {
                return ResolvedLink(shareURL: item.url,
                                    passcode: item.password ?? "",
                                    name: item.title,
                                    driver: "",
                                    notice: "未能获取到新链接，已为你准备原始链接")
            }
            throw PanHubError.message("获取失败（\(http.statusCode)），请重新搜索后再试")
        }

        let body = resp.data
        if resp.code == 1 && (body?.dead ?? false) {
            throw PanHubError.message(body?.message ?? "该资源暂无法获取")
        }
        if resp.code == 0 && (body?.limited ?? false) {
            throw PanHubError.message(
                body?.message ?? "你今天获取这个网盘的次数已经很多了，换个网盘试试或者明天再来吧。")
        }
        let shareURL = (body?.share_url ?? "").trimmingCharacters(in: .whitespaces)
        if resp.code == 0 && (body?.fallback ?? false) {
            let origin = shareURL.isEmpty ? item.url : shareURL
            guard !origin.isEmpty else {
                throw PanHubError.message("内容已过期，请重新搜索后再获取")
            }
            return ResolvedLink(shareURL: origin,
                                passcode: body?.passcode ?? item.password ?? "",
                                name: body?.name ?? item.title,
                                driver: body?.driver ?? "",
                                notice: body?.message ?? "未能获取到新链接，已为你准备原始链接")
        }
        guard resp.code == 0, !shareURL.isEmpty else {
            if !item.url.isEmpty {
                return ResolvedLink(shareURL: item.url,
                                    passcode: item.password ?? "",
                                    name: item.title,
                                    driver: "",
                                    notice: "未能获取到新链接，已为你准备原始链接")
            }
            throw PanHubError.message("内容已过期，请重新搜索后再获取")
        }
        return ResolvedLink(shareURL: shareURL,
                            passcode: body?.passcode ?? "",
                            name: body?.name ?? item.title,
                            driver: body?.driver ?? "",
                            notice: nil)
    }

    // MARK: 口令文案（对齐 src/utils/shareText.ts 的官方格式）

    static func shareText(_ resolved: ResolvedLink) -> String {
        let link = resolved.shareURL
        let name = resolved.name.trimmingCharacters(in: .whitespaces)
        let code = resolved.passcode

        if link.contains("pan.baidu.com") {
            let base = code.isEmpty ? "链接：\(link)" : "链接：\(link) 提取码：\(code)"
            return name.isEmpty
                ? base
                : "\(base) 我用百度网盘分享了「\(name)」，复制这段内容后打开百度网盘手机App，操作更方便哦"
        }
        if link.contains("pan.xunlei.com") {
            let hasPwd = link.range(of: "[?&]pwd=", options: .regularExpression) != nil
            let withPwd = (!code.isEmpty && !hasPwd)
                ? link + (link.contains("?") ? "&" : "?") + "pwd=\(code)#"
                : link
            return "\(withPwd) 复制这段内容后打开「手机迅雷 App」即可获取。无需下载在线查看，视频原画享倍速播放"
        }
        if link.contains("drive.uc.cn") {
            var lines = ["来自UC网盘分享文件："]
            if !name.isEmpty { lines.append("「\(name)」") }
            lines.append("上传下载快，畅享原画播放和云解压，可电视投屏。点击链接立刻保存。")
            lines.append("链接：\(link)")
            if !code.isEmpty { lines.append("提取码：\(code)") }
            return lines.joined(separator: "\n")
        }
        if link.contains("pan.quark.cn") {
            let head = name.isEmpty
                ? "点击链接或复制整段内容，打开「夸克APP」即可获取。"
                : "我用夸克网盘给你分享了「\(name)」，点击链接或复制整段内容，打开「夸克APP」即可获取。"
            return code.isEmpty ? "\(head)\n链接：\(link)" : "\(head)\n链接：\(link)\n提取码：\(code)"
        }
        var lines: [String] = []
        if !name.isEmpty { lines.append("「\(name)」") }
        lines.append("链接：\(link)")
        if !code.isEmpty { lines.append("提取码：\(code)") }
        lines.append("复制链接后打开对应网盘 App 即可获取。")
        return lines.joined(separator: "\n")
    }

    /// 喂给现有解析流程的文本：链接 + 提取码行，
    /// PanAPI.parseShare 能从整段文案里提取 pwd_id 与提取码。
    static func parseText(_ resolved: ResolvedLink) -> String {
        if resolved.passcode.isEmpty { return resolved.shareURL }
        if resolved.shareURL.range(of: "[?&]pwd=", options: .regularExpression) != nil {
            return resolved.shareURL
        }
        return "\(resolved.shareURL)\n提取码：\(resolved.passcode)"
    }
}
