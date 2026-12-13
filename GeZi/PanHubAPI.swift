import Foundation
import Security
import WebKit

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

// MARK: - 搜索诊断
//
// 真机出现过「周杰伦 / 全部网盘也搜不到」而服务器侧带票据实测有大量
// 结果，说明链路某一环在真机上断了，但旧版界面只显示「没搜到」，
// 无从定位。诊断把每一环的状态都记下来（不含票据/token 本身），
// 无结果或报错时展示在搜索页，用户截图即可区分：
// 票据没拿到 / 被限频 / 结果被保护需登录 / 服务端确实无结果 / 解析失败。

struct PanHubSearchDiagnostics: Equatable {
    var keyword = ""
    var catLabel = "全部网盘"
    var loggedIn = false
    /// 票据状态：缓存 / 新申请 / 申请失败（原因），不含票据内容
    var ticketState = "未申请"
    /// 原生请求 / 网页通道复核
    var channel = "原生请求"
    var httpStatus: Int?
    var chunkCount = 0
    /// 服务端搜索任务进度（chunk 的 done/total）
    var tasksDone: Int?
    var tasksTotal: Int?
    /// 服务端 done 事件报的结果总数
    var serverTotal: Int?
    var localTotal = 0
    var placeholderSeen = false
    var retried = false
    var decodeFailures = 0
    var pluginCount: Int?
    var safeMode: Bool?
    var elapsedMs = 0
    var note = ""

    var conclusion: String {
        if decodeFailures > 0 {
            return "服务端数据有 \(decodeFailures) 批没解析出来，是客户端解析问题"
        }
        if httpStatus == 429 { return "被服务端限频了，登录 PanHub 后额度更高" }
        if httpStatus == 401 { return "登录态失效，需要重新登录 PanHub" }
        if httpStatus == 403 { return "请求被服务端当机器人拦了（403）" }
        if ticketState.hasPrefix("申请失败") {
            return "匿名票据没申请成功，服务端不会给真实结果"
        }
        if placeholderSeen {
            return "结果被服务端保护，需要登录 PanHub 后再搜"
        }
        if safeMode == true || pluginCount == 0 {
            return "服务端没真正跑搜索（安全模式/无插件），多半是访客受限"
        }
        if chunkCount == 0 {
            return "没收到服务端任何数据，请求可能没真正发出去或被中间拦截"
        }
        if localTotal == 0 && serverTotal == 0 {
            return "服务端确实没搜到这个词的结果"
        }
        if localTotal == 0 {
            return "服务端有响应但本地没留下结果，看下面数字定位"
        }
        return "搜索正常"
    }

    var lines: [String] {
        var out: [String] = []
        out.append("结论：\(conclusion)")
        out.append("关键词「\(keyword)」· \(catLabel) · \(loggedIn ? "已登录" : "未登录") · \(channel)")
        out.append("票据：\(ticketState)")
        var parts: [String] = []
        if let httpStatus = httpStatus { parts.append("HTTP \(httpStatus)") }
        parts.append("收到 \(chunkCount) 批数据")
        if let tasksDone = tasksDone, let tasksTotal = tasksTotal {
            parts.append("服务端任务 \(tasksDone)/\(tasksTotal)")
        }
        if let serverTotal = serverTotal { parts.append("服务端结果 \(serverTotal) 条") }
        parts.append("本地结果 \(localTotal) 条")
        if let pluginCount = pluginCount { parts.append("插件 \(pluginCount)") }
        if let safeMode = safeMode { parts.append(safeMode ? "安全模式开" : "安全模式关") }
        out.append(parts.joined(separator: " · "))
        if placeholderSeen { out.append("见过「资源已被保护」占位结果\(retried ? "，已换票重试" : "")") }
        if decodeFailures > 0 { out.append("数据解析失败 \(decodeFailures) 批") }
        out.append("耗时 \(elapsedMs / 1000).\((elapsedMs % 1000) / 100) 秒")
        if !note.isEmpty { out.append(note) }
        return out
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
        // 容错解码：服务端偶尔把数字字段下发成字符串（或反过来），
        // 旧版一处类型对不上整批 payload 就解码失败、结果整批消失，
        // 界面只剩「没搜到」。这里逐字段兜底，单字段坏了不拖整批。
        func text(_ key: CodingKeys) -> String? {
            if let value = try? box.decodeIfPresent(String.self, forKey: key) {
                return value
            }
            if let number = try? box.decodeIfPresent(Double.self, forKey: key) {
                return number == number.rounded()
                    ? String(Int(number)) : String(number)
            }
            return nil
        }
        func number(_ key: CodingKeys) -> Double? {
            if let value = try? box.decodeIfPresent(Double.self, forKey: key) {
                return value
            }
            if let string = try? box.decodeIfPresent(String.self, forKey: key) {
                return Double(string)
            }
            return nil
        }
        url = text(.url) ?? ""
        password = text(.password)
        note = text(.note)
        datetime = text(.datetime)
        source = text(.source)
        tid = text(.tid)
        score = number(.score)
        matchLevel = number(.matchLevel).map { Int($0) }
        matchFallback = text(.matchFallback)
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
    /// 最近一次搜索的诊断（抛错时 searchOnce/webSearch 的局部诊断
    /// 靠这个带出来，界面才能显示 HTTP 状态等细节）
    private var lastDiagnostics: PanHubSearchDiagnostics?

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

    struct AnonTicketResult {
        var ticket: String?
        /// 诊断用状态文案，不含票据内容
        var state: String
        var httpStatus: Int?
    }

    /// 取匿名票据并报告状态：缓存未过期直接复用；force 时先清缓存再申请。
    func anonTicketDetailed(forceRefresh: Bool = false) async -> AnonTicketResult {
        if forceRefresh { PanHubAnonStore.clear() }
        if let cached = PanHubAnonStore.cached {
            return AnonTicketResult(ticket: cached, state: "已拿到（缓存）", httpStatus: nil)
        }

        var req = URLRequest(url: URL(string: Self.wxAuthBase + "/api/auth/anon")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        applyBrowserHeaders(&req)
        req.httpBody = try? JSONSerialization.data(
            withJSONObject: ["aud": "panhub.shenzjd.com"], options: [])

        do {
            let (data, response) = try await session.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode
            guard status == 200 else {
                return AnonTicketResult(ticket: nil,
                                        state: "申请失败（HTTP \(status ?? 0)）",
                                        httpStatus: status)
            }
            guard let resp = try? JSONDecoder().decode(AnonResponse.self, from: data),
                  let ticket = resp.ticket, !ticket.isEmpty else {
                return AnonTicketResult(ticket: nil,
                                        state: "申请失败（响应里没有票据）",
                                        httpStatus: status)
            }
            PanHubAnonStore.save(ticket: ticket, expiresIn: resp.expiresIn ?? 3600)
            return AnonTicketResult(ticket: ticket, state: "已拿到（新申请）", httpStatus: status)
        } catch {
            return AnonTicketResult(ticket: nil,
                                    state: "申请失败（网络：\(error.localizedDescription)）",
                                    httpStatus: nil)
        }
    }

    func anonTicket(forceRefresh: Bool = false) async -> String? {
        await anonTicketDetailed(forceRefresh: forceRefresh).ticket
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
        /// chunk：已完成任务数 / 总任务数；done：服务端结果总数
        var done: Int?
        var total: Int?
        var pluginCount: Int?
        var safeMode: Bool?

        enum CodingKeys: String, CodingKey {
            case merged, completedIndices, reachedLimit, message
            case done, total, pluginCount, safeMode
        }

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            // 逐字段容错：任一字段形态变了只丢该字段，不整批解码失败
            merged = (try? box.decodeIfPresent(PanHubMerged.self, forKey: .merged)) ?? nil
            completedIndices = (try? box.decodeIfPresent([Int].self, forKey: .completedIndices)) ?? nil
            reachedLimit = (try? box.decodeIfPresent(Bool.self, forKey: .reachedLimit)) ?? nil
            message = (try? box.decodeIfPresent(String.self, forKey: .message)) ?? nil
            done = (try? box.decodeIfPresent(Int.self, forKey: .done)) ?? nil
            total = (try? box.decodeIfPresent(Int.self, forKey: .total)) ?? nil
            pluginCount = (try? box.decodeIfPresent(Int.self, forKey: .pluginCount)) ?? nil
            safeMode = (try? box.decodeIfPresent(Bool.self, forKey: .safeMode)) ?? nil
        }
    }

    /// SSE 事件处理器：原生通道与网页兜底通道共用同一套合并逻辑。
    private struct SSEProcessor {
        var current: PanHubMerged
        var fresh: Bool
        var completed: [Int] = []
        var reachedLimit = false
        var sawPlaceholder = false
        var chunkCount = 0
        var decodeFailures = 0
        var tasksDone: Int?
        var tasksTotal: Int?
        var serverTotal: Int?
        var pluginCount: Int?
        var safeMode: Bool?

        init(initialMerged: PanHubMerged) {
            current = initialMerged
            fresh = initialMerged.isEmpty
        }

        /// 喂一个 SSE 事件；返回 true 表示流结束（done）。
        mutating func feed(event: String, data: String,
                           onChunk: (PanHubMerged) -> Void) throws -> Bool {
            guard !data.isEmpty,
                  let raw = data.data(using: .utf8),
                  let payload = try? JSONDecoder().decode(StreamPayload.self, from: raw) else {
                if !data.isEmpty { decodeFailures += 1 }
                return event == "done"
            }
            if let pluginCount = payload.pluginCount { self.pluginCount = pluginCount }
            if let safeMode = payload.safeMode { self.safeMode = safeMode }
            switch event {
            case "chunk":
                chunkCount += 1
                if let done = payload.done { tasksDone = done }
                if let total = payload.total { tasksTotal = total }
                if let merged = payload.merged {
                    let (clean, saw) = PanHubClient.stripPlaceholders(merged)
                    if saw { sawPlaceholder = true }
                    current = fresh ? clean : PanHubClient.merge(current, clean)
                    fresh = false
                    onChunk(current)
                }
                return false
            case "done":
                if let total = payload.total { serverTotal = total }
                if let merged = payload.merged {
                    let (clean, saw) = PanHubClient.stripPlaceholders(merged)
                    if saw { sawPlaceholder = true }
                    if fresh || !clean.isEmpty {
                        current = fresh ? clean : PanHubClient.merge(current, clean)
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

        func apply(to diag: inout PanHubSearchDiagnostics) {
            diag.chunkCount = chunkCount
            diag.tasksDone = tasksDone
            diag.tasksTotal = tasksTotal
            diag.serverTotal = serverTotal
            diag.placeholderSeen = sawPlaceholder
            diag.decodeFailures = decodeFailures
            diag.pluginCount = pluginCount
            diag.safeMode = safeMode
            diag.localTotal = PanHubClient.count(current)
        }

        var outcome: SearchOutcome {
            SearchOutcome(merged: current, completedIndices: completed,
                          reachedLimit: reachedLimit)
        }
    }

    /// 跑一轮流式搜索。chunk 到达即回调 onChunk；诊断经 onDiagnostics
    /// 在结束/报错时回传（无结果时界面展示，截图可定位断在哪一环）。
    ///
    /// 原生通道无结果时自动用网页通道复核一次：真机出现过原生请求
    /// 被服务端静默降级（回空结果、无占位、无报错）而网页正常的情况，
    /// 网页通道是在官方站页面里用它自己的 SDK 票据发 fetch，
    /// 与浏览器访问完全一致。复核有结果就用复核的。
    func search(keyword: String,
                cat: String,
                skipTasks: [Int],
                initialTotal: Int,
                maxResults: Int?,
                initialMerged: PanHubMerged,
                onChunk: @escaping (PanHubMerged) -> Void,
                onDiagnostics: ((PanHubSearchDiagnostics) -> Void)? = nil)
        async throws -> SearchOutcome {
        let started = Date()
        var diag = PanHubSearchDiagnostics()
        diag.keyword = keyword
        diag.catLabel = PanHubPlatform.searchCats.first { $0.value == cat }?.label ?? "全部网盘"
        diag.loggedIn = PanHubTokenStore.isLoggedIn

        func emit() {
            diag.elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
            onDiagnostics?(diag)
        }

        let ticketResult = await anonTicketDetailed()
        diag.ticketState = ticketResult.state

        var nativeOutcome: SearchOutcome?
        var nativeError: Error?
        do {
            let first = try await searchOnce(keyword: keyword, cat: cat,
                                             skipTasks: skipTasks,
                                             initialTotal: initialTotal,
                                             maxResults: maxResults,
                                             initialMerged: initialMerged,
                                             anonTicket: ticketResult.ticket,
                                             diagnostics: diag,
                                             onChunk: onChunk)
            diag = first.diagnostics
            if first.sawPlaceholder {
                // 票据失效/没带上：清缓存换新票重试一次
                diag.retried = true
                let fresh = await anonTicketDetailed(forceRefresh: true)
                diag.ticketState = fresh.state
                if let freshTicket = fresh.ticket, freshTicket != ticketResult.ticket {
                    let second = try await searchOnce(keyword: keyword, cat: cat,
                                                      skipTasks: skipTasks,
                                                      initialTotal: initialTotal,
                                                      maxResults: maxResults,
                                                      initialMerged: initialMerged,
                                                      anonTicket: freshTicket,
                                                      diagnostics: diag,
                                                      onChunk: onChunk)
                    diag = second.diagnostics
                    diag.retried = true
                    if !second.sawPlaceholder {
                        nativeOutcome = second.outcome
                    }
                }
            } else {
                nativeOutcome = first.outcome
            }
        } catch {
            nativeError = error
            if let last = lastDiagnostics { diag = last }
            if let panError = error as? PanHubError {
                diag.note = "原生通道报错：\(panError.localizedDescription)"
            }
        }

        if let outcome = nativeOutcome, Self.count(outcome.merged) > 0 {
            diag.localTotal = Self.count(outcome.merged)
            emit()
            return outcome
        }

        // 原生无结果（或报错/占位）：网页通道复核。继续搜索（已有结果）
        // 不复核，避免把已有结果冲掉。
        if initialTotal == 0 {
            let nativeNote = diag.note
            do {
                let web = try await webSearch(keyword: keyword, cat: cat,
                                              skipTasks: skipTasks,
                                              initialTotal: initialTotal,
                                              maxResults: maxResults,
                                              initialMerged: initialMerged,
                                              diagnostics: diag,
                                              onChunk: onChunk)
                diag = web.diagnostics
                if Self.count(web.outcome.merged) > 0 {
                    diag.note = "原生通道无结果，网页通道搜到了"
                    emit()
                    return web.outcome
                }
                diag.note = nativeNote.isEmpty
                    ? "原生与网页两个通道都无结果"
                    : nativeNote + "；网页通道复核也无结果"
                emit()
                if let outcome = nativeOutcome { return outcome }
                return web.outcome
            } catch {
                if let last = lastDiagnostics { diag = last }
                diag.note = (nativeNote.isEmpty ? "" : nativeNote + "；")
                    + "网页通道复核失败：\(error.localizedDescription)"
                emit()
                if let outcome = nativeOutcome { return outcome }
                if let nativeError = nativeError { throw nativeError }
                throw error
            }
        }

        emit()
        if let outcome = nativeOutcome { return outcome }
        throw nativeError ?? PanHubError.message("搜索异常")
    }

    private func searchOnce(keyword: String,
                            cat: String,
                            skipTasks: [Int],
                            initialTotal: Int,
                            maxResults: Int?,
                            initialMerged: PanHubMerged,
                            anonTicket: String?,
                            diagnostics: PanHubSearchDiagnostics,
                            onChunk: @escaping (PanHubMerged) -> Void)
        async throws -> (outcome: SearchOutcome, sawPlaceholder: Bool,
                         diagnostics: PanHubSearchDiagnostics) {
        var diag = diagnostics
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
        diag.httpStatus = http.statusCode
        if http.statusCode == 401 {
            diag.note = "原生通道 HTTP 401"
            lastDiagnostics = diag
            throw PanHubError.authRequired
        }
        if http.statusCode == 429 {
            diag.note = "原生通道 HTTP 429"
            lastDiagnostics = diag
            throw PanHubError.rateLimited
        }
        guard http.statusCode == 200 else {
            diag.note = "原生通道 HTTP \(http.statusCode)"
            lastDiagnostics = diag
            throw PanHubError.message("搜索服务暂时不可用（\(http.statusCode)），请稍后重试")
        }

        var processor = SSEProcessor(initialMerged: initialMerged)
        var eventName = "message"
        var dataText = ""

        func flushEvent() throws -> Bool {
            defer {
                eventName = "message"
                dataText = ""
            }
            return try processor.feed(event: eventName, data: dataText, onChunk: onChunk)
        }

        do {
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
            }
            _ = try flushEvent()
        } catch {
            processor.apply(to: &diag)
            lastDiagnostics = diag
            throw error
        }

        processor.apply(to: &diag)
        return (processor.outcome, processor.sawPlaceholder, diag)
    }

    /// 网页通道复核：在官方站页面上下文里发同样的搜索请求，
    /// 票据用站内 SDK 自己签发的那张，请求形态与浏览器一致。
    private func webSearch(keyword: String,
                           cat: String,
                           skipTasks: [Int],
                           initialTotal: Int,
                           maxResults: Int?,
                           initialMerged: PanHubMerged,
                           diagnostics: PanHubSearchDiagnostics,
                           onChunk: @escaping (PanHubMerged) -> Void)
        async throws -> (outcome: SearchOutcome,
                         diagnostics: PanHubSearchDiagnostics) {
        var diag = diagnostics
        diag.channel = "网页通道复核"
        lastDiagnostics = diag
        let result = try await PanHubWebSearcher.shared.search(
            keyword: keyword, cat: cat, skipTasks: skipTasks,
            initialTotal: initialTotal, maxResults: maxResults)
        diag.httpStatus = result.status
        diag.ticketState += result.ticketFound ? "；网页票据已拿到" : "；网页票据未拿到"

        var processor = SSEProcessor(initialMerged: initialMerged)
        for block in result.blocks {
            var event = "message"
            var data = ""
            for line in block.split(separator: "\n", omittingEmptySubsequences: false) {
                let text = String(line)
                if text.hasPrefix("event:") {
                    event = String(text.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                } else if text.hasPrefix("data:") {
                    data += String(text.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                }
            }
            if try processor.feed(event: event, data: data, onChunk: onChunk) { break }
        }
        processor.apply(to: &diag)
        return (processor.outcome, diag)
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

// MARK: - 网页通道搜索（兜底复核）
//
// 在隐藏 WKWebView 里打开 PanHub 官方站，用站内 wx-auth SDK 自己
// 签发的匿名票据在页面上下文里 fetch 同一条 search.stream，
// SSE 事件块经 messageHandler 回传原生侧解析。请求形态与浏览器
// 访问完全一致，用于原生请求被服务端静默降级时复核。

@MainActor
final class PanHubWebSearcher: NSObject, WKNavigationDelegate, WKScriptMessageHandler {

    static let shared = PanHubWebSearcher()

    struct WebResult {
        var blocks: [String]
        var status: Int?
        var ticketFound: Bool
    }

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<WebResult, Error>?
    private var blocks: [String] = []
    private var status: Int?
    private var ticketFound = false
    private var started = false
    private var timeoutTask: Task<Void, Never>?
    private var searchArgs: (keyword: String, cat: String, skipTasks: [Int],
                             initialTotal: Int, maxResults: Int?)?

    func search(keyword: String, cat: String, skipTasks: [Int],
                initialTotal: Int, maxResults: Int?) async throws -> WebResult {
        // 上一轮还没结束就先取消它，避免状态互相覆盖
        if continuation != nil {
            finish(.failure(CancellationError()))
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                self.blocks = []
                self.status = nil
                self.ticketFound = false
                self.started = false
                self.searchArgs = (keyword, cat, skipTasks, initialTotal, maxResults)

                let config = WKWebViewConfiguration()
                config.websiteDataStore = .default()
                config.userContentController.add(self, name: "geziSearch")
                let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844),
                                    configuration: config)
                web.navigationDelegate = self
                self.webView = web
                web.load(URLRequest(url: PanHubClient.siteURL,
                                    cachePolicy: .reloadIgnoringLocalCacheData))

                self.timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 75_000_000_000)
                    self?.finish(.failure(PanHubError.message("网页通道超时")))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(.failure(CancellationError()))
            }
        }
    }

    private func finish(_ result: Result<WebResult, Error>) {
        guard let cont = continuation else { return }
        continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView?.configuration.userContentController
            .removeScriptMessageHandler(forName: "geziSearch")
        webView = nil
        searchArgs = nil
        cont.resume(with: result)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !started, let args = searchArgs else { return }
        started = true
        Task { [weak self] in
            guard let self = self else { return }
            do {
                _ = try await webView.callAsyncJavaScript(
                    Self.script,
                    arguments: [
                        "kw": args.keyword,
                        "cat": args.cat,
                        "skipTasks": args.skipTasks.map { String($0) }.joined(separator: ","),
                        "initialTotal": args.initialTotal,
                        "maxResults": args.maxResults ?? 0,
                    ],
                    in: nil,
                    contentWorld: .page)
                self.finish(.success(WebResult(blocks: self.blocks,
                                               status: self.status,
                                               ticketFound: self.ticketFound)))
            } catch {
                self.finish(.failure(PanHubError.message(
                    "网页通道执行失败：\(error.localizedDescription)")))
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!,
                 withError error: Error) {
        finish(.failure(PanHubError.message("网页通道加载失败：\(error.localizedDescription)")))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        finish(.failure(PanHubError.message("网页通道加载失败：\(error.localizedDescription)")))
    }

    // MARK: WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        switch type {
        case "status":
            status = body["status"] as? Int
            ticketFound = body["ticket"] as? Bool ?? false
        case "block":
            if let block = body["block"] as? String {
                blocks.append(block)
            }
        default:
            break
        }
    }

    /// 页面内脚本：等 SDK 就绪 → 拿站内票据 → fetch SSE → 逐块回传。
    /// 参数由 callAsyncJavaScript 注入（kw/cat/skipTasks/initialTotal/maxResults）。
    private static let script = """
    let ticket = null;
    for (let i = 0; i < 50 && !ticket; i++) {
      try {
        const raw = localStorage.getItem('wxauth-anon');
        if (raw) {
          const o = JSON.parse(raw);
          if (o && o.ticket && (!o.expMs || o.expMs > Date.now())) ticket = o.ticket;
        }
      } catch (e) {}
      if (!ticket && window.WxAuth && WxAuth.getOrCreateAnonTicket) {
        try { ticket = await WxAuth.getOrCreateAnonTicket(); } catch (e) {}
      }
      if (!ticket) await new Promise(r => setTimeout(r, 200));
    }
    const params = new URLSearchParams({ kw: kw });
    if (cat) params.set('cat', cat);
    if (skipTasks) params.set('skipTasks', skipTasks);
    if (initialTotal > 0) params.set('initialTotal', String(initialTotal));
    if (maxResults > 0) params.set('maxResults', String(maxResults));
    const headers = { accept: 'text/event-stream' };
    if (ticket) headers['x-anon-ticket'] = ticket;
    try {
      const m = document.cookie.match(/(?:^|;\\s*)wxauth-token=([^;]+)/);
      if (m) headers['Authorization'] = 'Bearer ' + decodeURIComponent(m[1]);
    } catch (e) {}
    const resp = await fetch('/api/search.stream?' + params.toString(), {
      headers: headers,
      credentials: 'omit'
    });
    window.webkit.messageHandlers.geziSearch.postMessage({
      type: 'status', status: resp.status, ticket: !!ticket
    });
    if (!resp.ok || !resp.body) return resp.status;
    const reader = resp.body.getReader();
    const decoder = new TextDecoder();
    let buf = '';
    for (;;) {
      const chunk = await reader.read();
      if (chunk.done) break;
      buf += decoder.decode(chunk.value, { stream: true }).replace(/\\r\\n/g, '\\n');
      let idx;
      while ((idx = buf.indexOf('\\n\\n')) >= 0) {
        const block = buf.slice(0, idx);
        buf = buf.slice(idx + 2);
        if (block.trim()) {
          window.webkit.messageHandlers.geziSearch.postMessage({ type: 'block', block: block });
        }
      }
    }
    if (buf.trim()) {
      window.webkit.messageHandlers.geziSearch.postMessage({ type: 'block', block: buf });
    }
    return resp.status;
    """
}
