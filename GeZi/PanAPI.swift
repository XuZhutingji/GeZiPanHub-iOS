import Foundation

// MARK: - 客户端身份档案

/// 取链与下载必须共用同一份身份，否则 CDN 会判定「取链是一个客户端、下载是另一个」，降速或直接 403。
struct PanProfile {
    var apiBase: String
    var pr: String
    var referer: String
    var origin: String
    var userAgent: String
    var secChUa: String?
    /// 客户端版本号，对应上游档案里的 ve。缺了它 /file/download 会判「不是官方客户端」。
    var clientVersion: String
    /// 系统标识，对应上游档案里的 sys。
    var clientSys: String

    static func of(_ kind: PanKind) -> PanProfile {
        switch kind {
        case .xunlei:
            // 迅雷接口走 XunleiAPI，这里只给下载中心提供 UA/Referer
            return PanProfile(
                apiBase: XunleiConst.apiBase,
                pr: "",
                referer: XunleiConst.referer,
                origin: XunleiConst.origin,
                userAgent: XunleiConst.apiUA,
                secChUa: nil,
                clientVersion: XunleiConst.clientVersion,
                clientSys: ""
            )
        case .uc:
            return PanProfile(
                apiBase: "https://pc-api.uc.cn",
                pr: "UCBrowser",
                referer: "https://drive.uc.cn/",
                origin: "https://drive.uc.cn",
                userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) uc-cloud-drive/2.5.20 Chrome/100.0.4896.160 Electron/18.3.5.4-b478491100 Safari/537.36 Channel/ucpan_other_ch",
                secChUa: "\"Not=A?Brand\";v=\"99\", \"Chromium\";v=\"100\", \"Google Chrome\";v=\"100\"",
                clientVersion: "1.8.8",
                clientSys: "win32"
            )
        default:
            return PanProfile(
                apiBase: "https://drive-pc.quark.cn",
                pr: "ucpro",
                referer: "https://pan.quark.cn/",
                origin: "https://pan.quark.cn",
                userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) quark-cloud-drive/3.14.2 Chrome/112.0.5615.165 Electron/24.1.3.8 Safari/537.36 Channel/pckk_other_ch",
                secChUa: nil,
                clientVersion: "3.14.2",
                clientSys: "win32"
            )
        }
    }
}

struct PanError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

// MARK: - 接口

final class PanAPI {

    static let shared = PanAPI()

    /// 游客会话：自己维护 Cookie 存储，token 响应里下发的 __sdid/__puus 会被自动带上。
    private let guestSession: URLSession
    /// 登录会话：关闭自动 Cookie，只发我们在请求头里显式写的那一份。
    /// 两套分开是为了避免「URLSession 存的游客 Cookie」和「网页登录抓的账号 Cookie」
    /// 混成一条同名重复的 Cookie 头，服务端会直接 400 / 401。
    private let plainSession: URLSession

    init() {
        let guestConfig = URLSessionConfiguration.default
        guestConfig.timeoutIntervalForRequest = 20
        guestConfig.timeoutIntervalForResource = 60
        guestConfig.httpShouldSetCookies = true
        guestConfig.httpCookieAcceptPolicy = .always
        guestSession = URLSession(configuration: guestConfig)

        let plainConfig = URLSessionConfiguration.ephemeral
        plainConfig.timeoutIntervalForRequest = 20
        plainConfig.timeoutIntervalForResource = 60
        plainConfig.httpShouldSetCookies = false
        plainConfig.httpCookieStorage = nil
        plainSession = URLSession(configuration: plainConfig)
    }

    private var session: URLSession {
        cookieText.isEmpty ? guestSession : plainSession
    }

    /// 用户在设置里自行填的 Cookie（可为空；分享解析游客身份就够，下载大文件要登录）。
    var cookieText: String {
        UserDefaults.standard.string(forKey: "gezi.cookie") ?? ""
    }

    /// 网页登录抓到的 Cookie 存进来。
    func saveCookie(_ text: String) {
        UserDefaults.standard.set(text, forKey: "gezi.cookie")
        // 账号换了就清掉旧的游客 Cookie，避免同一域名下两套凭证打架
        if let store = guestSession.configuration.httpCookieStorage {
            for cookie in store.cookies ?? [] { store.deleteCookie(cookie) }
        }
    }

    // MARK: 链接解析

    /// 从整段分享文案里认出四家的分享链接与提取码。
    ///
    /// 规则对齐上游 ShareUrlParser.cs 并补齐真机实测的坑：
    /// - 文案里链接前后都有话（「我用夸克分享了…链接：…提取码：…」），
    ///   先把所有 URL 抠出来，取第一条已知网盘 host 的；旧实现按
    ///   「第二个 http」截断，链接前的文案会让它把链接本身截没。
    /// - 迅雷分享 ID 带连字符/下划线（形如 VP8h-oL2-rssBLkfWQEdZPMnA1），
    ///   字符集必须含 -_，否则认不出是哪家。
    /// - 提取码先看链接里的 pwd= 参数，再看文案里的
    ///   提取码/密码/访问码/口令：xxxx（负向后顾防把分享 ID 里的 pwd 当提取码）。
    func parseShare(_ text: String) -> ShareRef? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }

        // 抠出文案里的全部 URL（中文标点/括号不算 URL 的一部分）
        var urls: [String] = []
        if let re = try? NSRegularExpression(
            pattern: "https?://[^\\s，。；、）】」』\"'<>]+") {
            let ns = trimmed as NSString
            for match in re.matches(in: trimmed, options: [],
                                    range: NSRange(location: 0, length: ns.length)) {
                var u = ns.substring(with: match.range)
                while let last = u.last, ".,;:!?，。；：！？".contains(last) {
                    u = String(u.dropLast())
                }
                urls.append(u)
            }
        }
        // 没写协议头时（pan.quark.cn/s/xxxx）整段当链接看
        if urls.isEmpty { urls = [trimmed] }

        func kind(of url: String) -> PanKind? {
            let lower = url.lowercased()
            if lower.contains("quark.cn") { return .quark }
            if lower.contains("drive.uc.cn") || lower.contains("uc.cn") { return .uc }
            if lower.contains("aliyundrive.com") || lower.contains("alipan.com") { return .aliyun }
            if lower.contains("xunlei.com") { return .xunlei }
            return nil
        }

        guard let link = urls.first(where: { kind(of: $0) != nil }),
              let pan = kind(of: link) else {
            return nil
        }

        let idPattern: String
        switch pan {
        case .quark, .uc: idPattern = "/s/([A-Za-z0-9]{8,24})"
        case .aliyun: idPattern = "/s/([A-Za-z0-9]{8,16})"
        case .xunlei: idPattern = "/s/([A-Za-z0-9_-]{16,40})"
        }
        var pwdId = PanAPI.firstGroup(idPattern, link) ?? ""
        while pwdId.hasSuffix("-") || pwdId.hasSuffix("_") {
            pwdId = String(pwdId.dropLast())
        }
        if pwdId.isEmpty { return nil }

        var passcode = PanAPI.firstGroup("[?&]pwd=([A-Za-z0-9]+)", link) ?? ""
        if passcode.isEmpty {
            passcode = PanAPI.firstGroup(
                "(?<![/A-Za-z0-9])(?:提取码|提取碼|密码|密碼|访问码|訪問碼|口令|pwd|PWD|Pwd)\\s*[=:：]?\\s*([A-Za-z0-9]{1,12})",
                trimmed) ?? ""
        }

        var startFid = "0"
        if pan == .quark || pan == .uc,
           let fid = PanAPI.firstGroup("/([A-Za-z0-9]{32})(?:-[^/?#]*)?", link),
           fid != pwdId {
            startFid = fid
        }

        return ShareRef(pan: pan, pwdId: pwdId, passcode: passcode,
                        startFid: startFid, raw: link)
    }

    private static func firstGroup(_ pattern: String, _ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = re.firstMatch(in: text, options: [], range: range), match.numberOfRanges > 1 else { return nil }
        let r = match.range(at: 1)
        if r.location == NSNotFound { return nil }
        return ns.substring(with: r)
    }

    // MARK: 分享凭证

    func stoken(for ref: ShareRef) async throws -> String {
        let profile = PanProfile.of(ref.pan)
        let json = try await request(profile, path: "/1/clouddrive/share/sharepage/token",
                                     query: [:],
                                     body: ["pwd_id": ref.pwdId, "passcode": ref.passcode])
        guard let data = json["data"] as? [String: Any], let token = data["stoken"] as? String, !token.isEmpty else {
            throw PanError(message: "这个分享拿不到访问凭证，可能已被取消或提取码不对")
        }
        return token
    }

    // MARK: 目录

    struct PageResult {
        var entries: [CloudEntry]
        var total: Int
        var title: String
    }

    func listPage(ref: ShareRef, stoken: String, dirFid: String, page: Int) async throws -> PageResult {
        let profile = PanProfile.of(ref.pan)
        let query: [String: String] = [
            "pwd_id": ref.pwdId,
            "stoken": stoken,
            "pdir_fid": dirFid,
            "force": "0",
            "_page": "\(page)",
            "_size": "50",
            "_fetch_banner": "0",
            "_fetch_share": "1",
            "_fetch_total": "1",
            "_sort": "file_type:asc,updated_at:desc",
            "ver": "2",
            "fetch_share_full_path": "0",
        ]
        let json = try await request(profile, path: "/1/clouddrive/share/sharepage/detail", query: query, body: [:])

        var entries: [CloudEntry] = []
        var title = "分享 \(ref.pwdId)"
        if let data = json["data"] as? [String: Any] {
            if let list = data["list"] as? [[String: Any]] {
                for item in list {
                    let fid = item["fid"] as? String ?? ""
                    if fid.isEmpty { continue }
                    entries.append(CloudEntry(
                        id: fid,
                        name: item["file_name"] as? String ?? "未命名",
                        size: PanAPI.int64(item["size"]),
                        isDir: PanAPI.bool(item["dir"]),
                        token: item["share_fid_token"] as? String ?? ""
                    ))
                }
            }
            if let share = data["share"] as? [String: Any], let t = share["title"] as? String, !t.isEmpty {
                title = t
            }
        }
        var total = 0
        if let meta = json["metadata"] as? [String: Any] {
            total = Int(PanAPI.int64(meta["_total"]))
        }
        if total == 0 { total = entries.count }
        return PageResult(entries: entries, total: total, title: title)
    }

    // MARK: 直链

    struct DownloadInfo {
        var url: String
        var name: String
        var size: Int64
    }

    func downloadInfo(ref: ShareRef, stoken: String, entry: CloudEntry) async throws -> DownloadInfo {
        let profile = PanProfile.of(ref.pan)
        let body: [String: Any] = [
            "fids": [entry.id],
            "fids_token": [entry.token],
            "pwd_id": ref.pwdId,
            "stoken": stoken,
        ]

        // 对齐上游 GetShareDownloadAsync：入口 1 网页端 ft → 入口 2 基础参数 → 入口 3 移动端。
        // 只问一个入口时，某些账号/网络下会拿到空 data，看起来就是「点了没反应」。
        let attempts: [[String: String]] = [
            ["entry": "ft"],
            ["uc_param_str": ""],
            ["uc_param_str": "", "fr": "android"],
        ]

        var best: DownloadInfo?
        var lastError: PanError?

        for extra in attempts {
            do {
                let json = try await request(profile, path: "/1/clouddrive/file/download", query: extra, body: body)
                guard let data = json["data"] as? [[String: Any]] else { continue }
                for item in data {
                    guard let url = item["download_url"] as? String, url.count > 20 else { continue }
                    var name = entry.name
                    if let n = item["file_name"] as? String, !n.isEmpty { name = n }
                    let size = max(entry.size, PanAPI.int64(item["size"]))
                    let info = DownloadInfo(url: url, name: name, size: size)
                    if best == nil || info.url.count > (best?.url.count ?? 0) { best = info }
                }
                if best != nil { break }
            } catch let error as PanError {
                lastError = error
            } catch {
                lastError = PanError(message: error.localizedDescription)
            }
        }

        if let best = best { return best }
        throw lastError ?? PanError(message: "接口没返回直链（data 为空），换个入口也没用，可能这个文件被限制下载")
    }

    // MARK: 请求

    private func request(_ profile: PanProfile, path: String, query: [String: String], body: [String: Any]) async throws -> [String: Any] {
        guard var comps = URLComponents(string: profile.apiBase + path) else {
            throw PanError(message: "地址拼装失败")
        }
        // 基础参数必须带齐 pr / fr / sys / ve，少一个就会被判非官方客户端。
        var params: [(String, String)] = [
            ("pr", profile.pr),
            ("fr", "pc"),
        ]
        if !profile.clientSys.isEmpty { params.append(("sys", profile.clientSys)) }
        if !profile.clientVersion.isEmpty { params.append(("ve", profile.clientVersion)) }
        for (key, value) in query {
            if let index = params.firstIndex(where: { $0.0 == key }) {
                params[index].1 = value
            } else {
                params.append((key, value))
            }
        }
        comps.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = comps.url else { throw PanError(message: "地址拼装失败") }

        var req = URLRequest(url: url)
        req.httpMethod = body.isEmpty ? "GET" : "POST"
        applyHeaders(&req, profile: profile, isAPI: true)
        if !body.isEmpty {
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
            req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw PanError(message: "网络没有响应")
        }
        if http.statusCode == 401 || http.statusCode == 412 {
            // 夸克/UC 的 401 会把真实原因写在 body 里，例如
            // {"status":401,"code":31001,"message":"require login [pc web guest only allows single image]"}
            // 只看状态码会误报成「链接失效」。
            if let json = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] {
                let code = PanAPI.int64(json["code"])
                let raw = json["message"] as? String ?? ""
                throw PanError(message: PanAPI.authMessage(code: code, raw: raw, status: http.statusCode))
            }
            throw PanError(message: "请求被拦截（\(http.statusCode)），服务端没给原因")
        }
        guard http.statusCode == 200 else {
            // 400 这类网关级报错，正文可能是一小段 HTML 或 JSON，尽量把有用的部分带出来
            var detail = ""
            if let json = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] {
                let code = PanAPI.int64(json["code"])
                let message = json["message"] as? String ?? ""
                detail = message
                if code != 0 { detail = detail.isEmpty ? "错误码 \(code)" : "\(detail)（\(code)）" }
            }
            if detail.isEmpty {
                let raw = String(data: data.prefix(160), encoding: .utf8) ?? ""
                detail = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            }
            throw PanError(message: "接口返回 \(http.statusCode)\(detail.isEmpty ? "" : "：" + detail)")
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            throw PanError(message: "返回内容不是 JSON")
        }

        let code = PanAPI.int64(json["code"])
        if code != 0 {
            let message = json["message"] as? String ?? "错误码 \(code)"
            throw PanError(message: PanAPI.friendlyCode(code, message))
        }
        let status = PanAPI.int64(json["status"])
        if status != 0 && status != 200 {
            let message = json["message"] as? String ?? "状态 \(status)"
            throw PanError(message: PanAPI.friendlyCode(status, message))
        }
        return json
    }

    private func applyHeaders(_ req: inout URLRequest, profile: PanProfile, isAPI: Bool) {
        req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(isAPI ? "application/json, text/plain, */*"
                           : "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
                      forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        req.setValue(profile.referer, forHTTPHeaderField: "Referer")
        req.setValue(profile.origin, forHTTPHeaderField: "Origin")
        req.setValue(isAPI ? "empty" : "document", forHTTPHeaderField: "Sec-Fetch-Dest")
        req.setValue(isAPI ? "cors" : "navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
        req.setValue("same-site", forHTTPHeaderField: "Sec-Fetch-Site")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("no-cache", forHTTPHeaderField: "Pragma")
        if let sec = profile.secChUa { req.setValue(sec, forHTTPHeaderField: "Sec-Ch-Ua") }
        let cookie = cookieText
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
    }

    // MARK: 数值转换

    private static func int64(_ value: Any?) -> Int64 {
        if let n = value as? Int64 { return n }
        if let n = value as? Int { return Int64(n) }
        if let n = value as? Double { return Int64(n) }
        if let s = value as? String, let n = Int64(s) { return n }
        if let b = value as? Bool { return b ? 1 : 0 }
        return 0
    }

    private static func bool(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? Int { return n != 0 }
        if let s = value as? String { return s == "1" || s.lowercased() == "true" }
        return false
    }

    static func authMessage(code: Int64, raw: String, status: Int) -> String {
        let lower = raw.lowercased()
        if lower.contains("require login") || lower.contains("guest only") {
            return "夸克/UC 现在限制未登录下载：游客只能直连单张图片，压缩包、视频这类文件必须登录。点右上角头像登录自己的网盘账号，再回来点下载。"
        }
        if code == 31001 {
            return "文件不存在或已被删除"
        }
        if status == 412 {
            return "请求被风控拦截（412），稍后再试，或登录账号后再下"
        }
        return raw.isEmpty ? "请求被拦截（\(status)）" : raw
    }

    private static func friendlyCode(_ code: Int64, _ message: String) -> String {
        switch code {
        case 41004: return "这个分享需要提取码，请在链接后面加上「提取码：xxxx」"
        case 41006: return "提取码不对"
        case 41008: return "分享已失效或被取消"
        case 41010: return "分享正在审核，暂时打不开"
        case 31001: return "文件不存在或已被删除"
        case 401: return "需要登录（可在设置里填自己的 Cookie）"
        default: return message
        }
    }
}
