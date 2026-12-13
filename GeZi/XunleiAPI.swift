import Foundation
import Security
import CryptoKit

// MARK: - 迅雷云盘接入
//
// 协议依据上游 GeZi-downloader（AGPL-3.0）src/GeZi.Providers/Xunlei/：
// - XunleiConstants.cs  端点、两套 client_id、UA、captcha 盐
// - XunleiClient.cs     分享列目录 / 转存取直链 / captcha 自动重试
// - XunleiLogin.cs      账号登录与令牌刷新（网页 / App 两套刷新形态）
// - XunleiProtocol.cs   captcha_sign 的 10 层链式 md5
// - src/GeZi/WebLoginWindow.cs    网页登录令牌在 localStorage 的位置
// - src/GeZi/XunleiCaptchaFetcher.cs  网页 captcha 与 deviceid 成对取回
//
// 几个必须搞清的结论（都来自参考实现的实测注释）：
// 1. 登录走网页版：WKWebView 打开 pan.xunlei.com 登录后，令牌在
//    localStorage["credentials_Xqp0kJBXWhwaTpB6"]（多账号带 @<sub> 后缀，
//    sub 在 current_sub），JSON 含 access_token / refresh_token / sub。
//    access_token 即 pan_token，调 api-pan.xunlei.com 时作
//    Authorization: Bearer。网页 captcha 在 localStorage["captcha_<aud>"]
//    （含 token 与 expires_at），deviceid 在 localStorage["deviceid"]
//    （wdi10.<64hex>），Cookie 里另有一份 div101.<32hex>，两份都要留：
//    服务端判 device not match 时认的是签 captcha 时用的那份，失败要换另一份重试。
// 2. client_id 必须与签发 token 的客户端一致：从 token 的 JWT aud 解析
//    （aud 可能是字符串或数组），解析不到退回网页版 Xqp0kJBXWhwaTpB6。
//    网页 token 配网页 captcha，App（手机号账号登录）token 配 App 的
//    captcha/init，混用会被判 captcha_invalid / client_id not match。
// 3. captcha 自动申请（App 体系）：POST xluser-ssl.xunlei.com
//    /v1/shield/captcha/init，meta.captcha_sign 是以
//    AppClientId+版本+包名+device_id+毫秒时间戳为种子、按固定顺序对
//    10 个盐逐轮 md5 后加 "1." 前缀；meta.user_id 要带真实用户
//    （credential 的 sub 或 JWT 的 sub），空值只发降级 token。
//    网页体系的 captcha_sign 是混淆函数，不复现算法，改为让隐藏
//    WKWebView 打开官方站、由网页自己生成后读 localStorage（见
//    XunleiLoginSheet.swift 的 XunleiWebCaptchaFetcher）。
// 4. 分享列目录两个接口：根目录 GET /drive/v1/share
//    （share_id/pass_code/limit/page_token/device_id/client_id），响应带
//    share_status（PASS_CODE_EMPTY/NEED/ERROR）与 pass_code_token；
//    子目录 GET /drive/v1/share/detail 必须带 pass_code_token。
//    device_id 必带，缺了服务端报 device_id is empty。
// 5. 没有真正的免转存：/drive/v1/files/{id} 只认自己网盘的 file_id。
//    分享条目自带 web_content_link / link.url 且有效期够时可直下；
//    否则先 POST /drive/v1/share/restore 转存到自己网盘的 GeZi 文件夹，
//    再 GET /drive/v1/files/{新id} 取 web_content_link /
//    links["application/octet-stream"].url / medias[].link.url，
//    新 id 在响应 params.trace_file_ids（JSON 字符串）里。
//    转存副本绝不能取完链就删（CDN 回源会 503），下载完成/删除任务时
//    再 POST /drive/v1/files:batchDelete 清理（移入回收站）。
// 6. 令牌刷新分两套：网页 refresh_token 用网页 client_id、JSON body、
//    桌面 UA + client hints、不带 client_secret；App refresh_token 用
//    App client_id/secret、表单 body、安卓 UA。混用会被拒绝。
//
// 登录方式取舍：优先网页登录（与现有夸克/UC 登录页同形态，用户可扫码），
// 拿到 refresh_token 可长期续期；参考里的手机号短信/密码登录（安卓协议）
// 需要在 App 里收密码且可能触发安全验证，这一版不做，接口结论保留在
// 上面第 3/6 条，App 体系 captcha 与刷新代码已按参考实现，
// 若将来接入账号登录可直接复用。

// MARK: - 常量（对齐 XunleiConstants.cs）

enum XunleiConst {
    static let apiBase = "https://api-pan.xunlei.com"
    static let authBase = "https://xluser-ssl.xunlei.com"
    static let referer = "https://pan.xunlei.com/"
    static let origin = "https://pan.xunlei.com"
    static let apiUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    static let clientVersion = "8.31.0.9726"
    static let pageSize = 100
    static let tempFolderName = "GeZi"

    /// 网页版 client_id（pan.xunlei.com）
    static let webClientId = "Xqp0kJBXWhwaTpB6"
    /// 安卓客户端 client_id / secret（账号登录体系）
    static let appClientId = "Xp6vsxz_7IYVw2BB"
    static let appClientSecret = "Xp6vsy4tN9toTVdMSpomVdXpRmES"
    static let appVersion = "8.31.0.9726"
    static let appPackageName = "com.xunlei.downloadprovider"
    static let appUA = "ANDROID-com.xunlei.downloadprovider/8.31.0.9726 netWorkType/5G appid/40 "
        + "deviceName/Xiaomi_M2004j7ac deviceModel/M2004J7AC OSVersion/12 "
        + "protocolVersion/301 platformVersion/10 sdkVersion/512000 "
        + "Oauth2Client/0.9 (Linux 4_14_186-perf-gddfs8vbb238b) (JAVA 0)"
    static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let desktopSecChUa = "\"Google Chrome\";v=\"131\", \"Chromium\";v=\"131\", \"Not_A Brand\";v=\"24\""

    /// captcha_sign 的 10 个盐，顺序不能变
    static let captchaSalts = [
        "9uJNVj/wLmdwKrJaVj/omlQ",
        "Oz64Lp0GigmChHMf/6TNfxx7O9PyopcczMsnf",
        "Eb+L7Ce+Ej48u",
        "jKY0",
        "ASr0zCl6v8W4aidjPK5KHd1Lq3t+vBFf41dqv5+fnOd",
        "wQlozdg6r1qxh0eRmt3QgNXOvSZO6q/GXK",
        "gmirk+ciAvIgA/cxUUCema47jr/YToixTT+Q6O",
        "5IiCoM9B1/788ntB",
        "P07JH0h6qoM6TSUAK2aL9T5s2QBVeY9JWvalf",
        "+oK0AN",
    ]
}

// MARK: - 凭证

struct XunleiCredential: Codable, Equatable {
    var accessToken: String
    var refreshToken: String
    var sub: String
    var deviceId: String
    var altDeviceId: String
    var captchaToken: String
}

enum XunleiCredentialStore {
    private static let service = "com.example.gezi.xunlei"
    private static let account = "credential"
    private static let fallbackKey = "gezi.xunlei.credential"

    static func load() -> XunleiCredential? {
        if let data = keychainRead(),
           let cred = try? JSONDecoder().decode(XunleiCredential.self, from: data),
           !cred.accessToken.isEmpty {
            return cred
        }
        if let data = UserDefaults.standard.data(forKey: fallbackKey),
           let cred = try? JSONDecoder().decode(XunleiCredential.self, from: data),
           !cred.accessToken.isEmpty {
            return cred
        }
        return nil
    }

    static func save(_ cred: XunleiCredential) {
        guard let data = try? JSONEncoder().encode(cred) else { return }
        if keychainWrite(data) {
            UserDefaults.standard.removeObject(forKey: fallbackKey)
        } else {
            UserDefaults.standard.set(data, forKey: fallbackKey)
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

    private static func keychainRead() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else {
            return nil
        }
        return item as? Data
    }

    private static func keychainWrite(_ data: Data) -> Bool {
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

// MARK: - 签名（对齐 XunleiProtocol.cs）

enum XunleiSign {
    static func md5Hex(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// captcha_sign：种子逐轮链式 md5，最后加 "1." 前缀
    static func captchaSign(deviceId: String, timestamp: String) -> String {
        var digest = XunleiConst.appClientId + XunleiConst.appVersion
            + XunleiConst.appPackageName + deviceId + timestamp
        for salt in XunleiConst.captchaSalts {
            digest = md5Hex(digest + salt)
        }
        return "1." + digest
    }
}

// MARK: - 客户端

final class XunleiAPI {

    static let shared = XunleiAPI()

    private let session: URLSession
    private var credential: XunleiCredential?
    private var captchaToken = ""
    private var deviceId = ""
    private var altDeviceId = ""
    private var passCodeTokens: [String: String] = [:]
    private var lastCaptchaError = ""

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        session = URLSession(configuration: config)
        credential = XunleiCredentialStore.load()
        if let cred = credential {
            captchaToken = cred.captchaToken
            deviceId = cred.deviceId
            altDeviceId = cred.altDeviceId
        }
    }

    var isLoggedIn: Bool {
        !(credential?.accessToken ?? "").isEmpty
    }

    func saveCredential(_ cred: XunleiCredential) {
        credential = cred
        captchaToken = cred.captchaToken
        deviceId = cred.deviceId
        altDeviceId = cred.altDeviceId
        XunleiCredentialStore.save(cred)
    }

    func clearCredential() {
        credential = nil
        captchaToken = ""
        deviceId = ""
        altDeviceId = ""
        passCodeTokens = [:]
        XunleiCredentialStore.clear()
    }

    private func persistCredential() {
        guard var cred = credential else { return }
        cred.captchaToken = captchaToken
        cred.deviceId = deviceId
        cred.altDeviceId = altDeviceId
        credential = cred
        XunleiCredentialStore.save(cred)
    }

    // MARK: token 解析

    private func jwtPayload(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let pad = payload.count % 4
        if pad == 2 { payload += "==" }
        if pad == 3 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return nil }
        return dict
    }

    /// client_id 必须等于 token 的 aud，解析不到退回网页版默认值
    var clientId: String {
        guard let token = credential?.accessToken,
              let payload = jwtPayload(token) else {
            return XunleiConst.webClientId
        }
        if let aud = payload["aud"] as? String, !aud.isEmpty { return aud }
        if let auds = payload["aud"] as? [Any],
           let first = auds.first as? String, !first.isEmpty { return first }
        return XunleiConst.webClientId
    }

    private var isAppToken: Bool { clientId == XunleiConst.appClientId }

    private var userId: String {
        if let sub = credential?.sub, !sub.isEmpty { return sub }
        guard let token = credential?.accessToken,
              let payload = jwtPayload(token) else { return "" }
        return (payload["sub"] as? String) ?? (payload["user_id"] as? String) ?? ""
    }

    // MARK: JSON 小工具

    private func str(_ dict: [String: Any]?, _ key: String) -> String? {
        guard let value = dict?[key] else { return nil }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private func int64(_ value: Any?) -> Int64 {
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String, let n = Int64(s) { return n }
        return 0
    }

    private func dict(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    private func array(_ value: Any?) -> [[String: Any]]? {
        value as? [[String: Any]]
    }

    // MARK: 分享列目录

    func listShare(ref: ShareRef, parentFid: String) async throws -> PanAPI.PageResult {
        try requireLogin()
        // 迅雷根目录 parent_id 是空串，不是夸克习惯的 "0"
        let parent = (parentFid == "0") ? "" : parentFid
        let isRoot = parent.isEmpty

        var merged: [CloudEntry] = []
        var seen = Set<String>()
        var pageToken = ""

        for _ in 0..<100 {
            var query: [String: String] = [
                "share_id": ref.pwdId,
                "limit": "\(XunleiConst.pageSize)",
                "page_token": pageToken,
                "device_id": deviceId,
                "client_id": XunleiConst.webClientId,
            ]
            let path: String
            if isRoot {
                query["pass_code"] = ref.passcode
                path = "/drive/v1/share"
            } else {
                query["parent_id"] = parent
                if (passCodeTokens[ref.pwdId] ?? "").isEmpty {
                    await primePassCodeToken(ref: ref)
                }
                query["pass_code_token"] = passCodeTokens[ref.pwdId] ?? ""
                path = "/drive/v1/share/detail"
            }

            let res = try await send(path: path, query: query, method: "GET", body: nil)

            if isRoot {
                // 这三种情况服务端回 200 且 files 为空，不识别会误判成空目录
                switch str(res, "share_status") ?? "" {
                case "PASS_CODE_EMPTY", "PASS_CODE_NEED":
                    throw PanError(message: "该迅雷分享需要提取码，请在链接后面带上提取码")
                case "PASS_CODE_ERROR":
                    throw PanError(message: "迅雷分享提取码错误")
                default:
                    break
                }
                if let pct = str(res, "pass_code_token"), !pct.isEmpty {
                    passCodeTokens[ref.pwdId] = pct
                }
            }

            guard let files = array(res["files"]) ?? array(res["list"]) else {
                let msg = str(res, "error_description") ?? str(res, "message")
                    ?? str(res, "error") ?? "未返回文件列表"
                throw PanError(message: "迅雷云盘读取分享失败：\(msg)（分享可能失效，或提取码错误）")
            }

            var added = 0
            for item in files {
                let entry = normalize(item)
                if entry.id.isEmpty || seen.contains(entry.id) { continue }
                seen.insert(entry.id)
                merged.append(entry)
                added += 1
            }
            pageToken = str(res, "next_page_token") ?? ""
            if added == 0 || pageToken.isEmpty { break }
        }

        return PanAPI.PageResult(entries: merged, total: merged.count,
                                 title: "迅雷分享")
    }

    private func primePassCodeToken(ref: ShareRef) async {
        let query: [String: String] = [
            "share_id": ref.pwdId,
            "pass_code": ref.passcode,
            "limit": "1",
            "page_token": "",
            "device_id": deviceId,
            "client_id": XunleiConst.webClientId,
        ]
        if let res = try? await send(path: "/drive/v1/share", query: query,
                                     method: "GET", body: nil),
           let pct = str(res, "pass_code_token"), !pct.isEmpty {
            passCodeTokens[ref.pwdId] = pct
        }
    }

    private func normalize(_ item: [String: Any]) -> CloudEntry {
        let kind = str(item, "kind") ?? ""
        let direct = str(item, "web_content_link")
            ?? str(dict(item["link"]), "url") ?? ""
        return CloudEntry(
            id: str(item, "id") ?? str(item, "file_id") ?? "",
            name: str(item, "name") ?? "未命名",
            size: int64(item["size"]),
            isDir: kind.lowercased() == "drive#folder" || kind.lowercased() == "folder",
            token: "",
            directUrl: direct
        )
    }

    // MARK: 取直链（转存 → 取链 → 下载完清理）

    struct FetchedLink {
        var info: PanAPI.DownloadInfo
        /// 转存出来的副本 id，下载完成/删除任务时清理；直链文件为 nil
        var storedId: String?
    }

    func downloadInfo(ref: ShareRef, entry: CloudEntry) async throws -> FetchedLink {
        try requireLogin()

        // 分享条目自带直链且有效期够：不转存，直接下
        if !entry.directUrl.isEmpty && Self.hasAdequateLifetime(entry.directUrl) {
            return FetchedLink(
                info: PanAPI.DownloadInfo(url: entry.directUrl,
                                          name: entry.name, size: entry.size),
                storedId: nil)
        }

        if (passCodeTokens[ref.pwdId] ?? "").isEmpty {
            await primePassCodeToken(ref: ref)
        }
        let pct = passCodeTokens[ref.pwdId] ?? ""

        let folderId = try await ensureTempFolder()
        let storedId = try await restoreShareFile(ref: ref, passCodeToken: pct,
                                                  file: entry, parentId: folderId)
        guard !storedId.isEmpty else {
            throw PanError(message: "「\(entry.name)」转存后未返回文件 ID")
        }

        do {
            let detail = try await fetchFileDetail(fid: storedId)
            let url = extractDownloadUrl(detail)
            guard !url.isEmpty else {
                throw PanError(message: "「\(entry.name)」未返回直链")
            }
            let size = max(entry.size, int64(detail["size"]))
            return FetchedLink(
                info: PanAPI.DownloadInfo(url: url, name: entry.name, size: size),
                storedId: storedId)
        } catch {
            // 没拿到直链就没有下载要保，副本当场清理，避免留在用户网盘里
            await cleanupStored([storedId])
            throw error
        }
    }

    /// 直链剩余有效期是否够撑一轮下载（对齐上游 LinkQuality：无过期参数视为够，
    /// Expires/expire/x-oss-expires 剩余 < 600 秒视为不够）
    static func hasAdequateLifetime(_ url: String) -> Bool {
        for key in ["Expires=", "expire=", "x-oss-expires="] {
            guard let range = url.range(of: key) else { continue }
            let tail = url[range.upperBound...]
            let digits = tail.prefix { $0.isNumber }
            guard let expires = Int64(digits), expires > 946_684_800 else { continue }
            return expires - Int64(Date().timeIntervalSince1970) >= 600
        }
        return true
    }

    private func ensureTempFolder() async throws -> String {
        if let existing = await findRootFolder(name: XunleiConst.tempFolderName),
           !existing.isEmpty {
            return existing
        }
        let body: [String: Any] = [
            "name": XunleiConst.tempFolderName,
            "parent_id": "",
            "kind": "drive#folder",
        ]
        let res = try await send(path: "/drive/v1/files", query: nil,
                                 method: "POST", body: body)
        let node = dict(res["file"]) ?? res
        guard let id = str(node, "id"), !id.isEmpty else {
            throw PanError(message: "迅雷云盘：创建临时转存目录失败（未返回 id）")
        }
        return id
    }

    private func findRootFolder(name: String) async -> String? {
        let query: [String: String] = [
            "parent_id": "",
            "limit": "100",
            "page_token": "",
            "device_id": deviceId,
            "client_id": XunleiConst.webClientId,
        ]
        guard let res = try? await send(path: "/drive/v1/files", query: query,
                                        method: "GET", body: nil),
              let files = array(res["files"]) else { return nil }
        for item in files {
            let kind = str(item, "kind") ?? ""
            if str(item, "name") == name
                && kind.lowercased().contains("folder") {
                return str(item, "id")
            }
        }
        return nil
    }

    private func restoreShareFile(ref: ShareRef, passCodeToken: String,
                                  file: CloudEntry, parentId: String) async throws -> String {
        let body: [String: Any] = [
            "share_id": ref.pwdId,
            "pass_code": ref.passcode,
            "pass_code_token": passCodeToken,
            "parent_id": parentId,
            "ancestor_ids": [String](),
            "file_ids": [file.id],
            "specify_parent_id": true,
        ]
        let res = try await send(path: "/drive/v1/share/restore", query: nil,
                                 method: "POST", body: body)

        // 首选 params.trace_file_ids（旧 id → 新 id 的 JSON 字符串）
        if let trace = str(dict(res["params"]), "trace_file_ids"), !trace.isEmpty,
           let data = trace.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data),
           let map = obj as? [String: Any],
           let mapped = str(map, file.id), !mapped.isEmpty {
            return mapped
        }
        for key in ["recycle_files", "restore_files", "files"] {
            if let arr = array(res[key]), let first = arr.first,
               let id = str(first, "id"), !id.isEmpty {
                return id
            }
        }
        return str(res, "file_id") ?? ""
    }

    private func fetchFileDetail(fid: String) async throws -> [String: Any] {
        let path = "/drive/v1/files/"
            + fid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        // 加速参数决定 CDN 主机与速度（参考实测差 10 倍以上），
        // 非媒体文件可能因此不返回链接，此时退回普通参数再取一次
        var query = fileQuery()
        query["_magic"] = "2021"
        query["usage"] = "PLAY"
        query["thumbnail_size"] = "SIZE_LARGE"
        query["with"] = "[\"hdr10\",\"subtitle_files\",\"task\",\"public_share_tag\"]"
        let res = try await send(path: path, query: query, method: "GET", body: nil)
        if !extractDownloadUrl(res).isEmpty { return res }
        return try await send(path: path, query: fileQuery(), method: "GET", body: nil)
    }

    private func fileQuery() -> [String: String] {
        ["device_id": deviceId, "client_id": clientId]
    }

    private func extractDownloadUrl(_ res: [String: Any]) -> String {
        if let direct = str(res, "web_content_link"), !direct.isEmpty {
            return direct
        }
        if let links = dict(res["links"]),
           let octet = str(dict(links["application/octet-stream"]), "url"),
           !octet.isEmpty {
            return octet
        }
        if let medias = array(res["medias"]) {
            for media in medias {
                if let u = str(dict(media["link"]), "url"), !u.isEmpty {
                    return u
                }
            }
        }
        return str(res, "download_url") ?? ""
    }

    /// 清理转存副本（下载完成/删除任务时调用）。失败不抛，只留痕到控制台，
    /// 删不掉只是网盘里留个残留文件，不该把下载任务标成失败。
    func cleanupStored(_ ids: [String]) async {
        let valid = ids.filter { !$0.isEmpty }
        guard !valid.isEmpty, isLoggedIn else { return }
        do {
            _ = try await send(path: "/drive/v1/files:batchDelete", query: nil,
                               method: "POST",
                               body: ["ids": valid, "space": ""])
        } catch {
            print("迅雷清理转存临时文件失败：\(error.localizedDescription)")
        }
    }

    // MARK: 请求（captcha 自动重试 + 401 刷新一次）

    private func requireLogin() throws {
        if !isLoggedIn {
            throw PanError(message: "迅雷云盘需要先登录：点左上角头像登录迅雷账号，再回来解析")
        }
    }

    private struct Outcome {
        var payload: [String: Any]?
        var needsCaptcha = false
        var status = 0
        var errorText = ""
    }

    private func send(path: String, query: [String: String]?,
                      method: String, body: [String: Any]?) async throws -> [String: Any] {
        var query = query
        // 设备号为空第一发就会撞 device_id is empty，先让网页把
        // captcha 与 deviceid 成对带回来（网页 token 体系）
        if deviceId.isEmpty && !isAppToken {
            await refreshWebCaptcha()
            if query?["device_id"] != nil { query?["device_id"] = deviceId }
        }

        var refreshed = false
        var altTried = false
        var captchaTried = false

        while true {
            let outcome = try await sendOnce(path: path, query: query,
                                             method: method, body: body)
            if let payload = outcome.payload { return payload }

            if outcome.status == 401 && !refreshed {
                refreshed = true
                if await refreshToken() { continue }
                throw PanError(message: "迅雷登录已过期，请点左上角头像重新登录迅雷")
            }

            if outcome.needsCaptcha {
                if !captchaTried {
                    captchaTried = true
                    let action = method + ":" + path
                    var fresh = ""
                    if isAppToken {
                        fresh = await initCaptcha(action: action)
                    }
                    if fresh.isEmpty && !isAppToken {
                        await refreshWebCaptcha()
                        fresh = captchaToken
                        if query?["device_id"] != nil {
                            query?["device_id"] = deviceId
                        }
                    }
                    if fresh.isEmpty && !isAppToken {
                        fresh = await initCaptcha(action: action)
                    }
                    if !fresh.isEmpty {
                        captchaToken = fresh
                        persistCredential()
                        continue
                    }
                    let why = lastCaptchaError.isEmpty ? "" : "（\(lastCaptchaError)）"
                    throw PanError(message: "迅雷云盘要求验证码，但自动申请 captcha_token 失败"
                        + why + "，请重新登录迅雷后再试")
                }
                // 网页 deviceid 有两份，第一次失败换另一份再试
                if !altTried && !altDeviceId.isEmpty && altDeviceId != deviceId {
                    altTried = true
                    swap(&deviceId, &altDeviceId)
                    if query?["device_id"] != nil { query?["device_id"] = deviceId }
                    persistCredential()
                    continue
                }
                throw PanError(message: "迅雷云盘验证码刷新后仍失败，请重新登录迅雷后再试"
                    + (outcome.errorText.isEmpty ? "" : "：\(outcome.errorText)"))
            }

            throw PanError(message: outcome.errorText.isEmpty
                ? "迅雷云盘接口返回 HTTP \(outcome.status)"
                : "迅雷云盘接口返回 HTTP \(outcome.status)：\(outcome.errorText)")
        }
    }

    private func sendOnce(path: String, query: [String: String]?,
                          method: String, body: [String: Any]?) async throws -> Outcome {
        var comps = URLComponents(string: XunleiConst.apiBase + path)!
        if let query = query, !query.isEmpty {
            comps.queryItems = query
                .filter { !$0.value.isEmpty }
                .sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue(XunleiConst.apiUA, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        req.setValue(XunleiConst.referer, forHTTPHeaderField: "Referer")
        req.setValue(XunleiConst.origin, forHTTPHeaderField: "Origin")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
        req.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        req.setValue("same-site", forHTTPHeaderField: "Sec-Fetch-Site")
        if !deviceId.isEmpty {
            req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        }
        req.setValue(XunleiConst.clientVersion, forHTTPHeaderField: "X-Client-Version")
        if let token = credential?.accessToken, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if !captchaToken.isEmpty {
            req.setValue(captchaToken, forHTTPHeaderField: "x-captcha-token")
        }
        if let body = body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        // 429 / 5xx / 网络抖动有限退避重试；401 与 captcha 不在这里重试
        var lastError: Error?
        for attempt in 1...3 {
            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw PanError(message: "网络没有响应")
                }
                let obj = (try? JSONSerialization.jsonObject(with: data))
                    as? [String: Any]
                let err = str(obj, "error") ?? ""
                if err == "captcha_required" || err == "captcha_invalid" {
                    return Outcome(payload: nil, needsCaptcha: true,
                                   status: http.statusCode,
                                   errorText: safeReason(obj))
                }
                if http.statusCode == 200, let obj = obj {
                    return Outcome(payload: obj, status: 200)
                }
                if (http.statusCode == 429 || http.statusCode >= 500) && attempt < 3 {
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                    continue
                }
                return Outcome(payload: nil, status: http.statusCode,
                               errorText: safeReason(obj))
            } catch let error as PanError {
                throw error
            } catch {
                lastError = error
                if attempt < 3 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                    continue
                }
            }
        }
        throw PanError(message: "迅雷云盘网络异常：\(lastError?.localizedDescription ?? "未知错误")")
    }

    /// 只抽 JSON 错误字段，绝不回吐响应原文（可能带 token）
    private func safeReason(_ obj: [String: Any]?) -> String {
        var msg = str(obj, "error_description") ?? str(obj, "errorDesc")
            ?? str(obj, "error") ?? str(obj, "message") ?? ""
        if let detail = str(obj, "detail"), !detail.isEmpty {
            msg = msg.isEmpty ? detail : "\(msg)（\(detail)）"
        }
        return msg
    }

    // MARK: captcha 申请（App 体系）

    private func initCaptcha(action: String) async -> String {
        let ts = "\(Int64(Date().timeIntervalSince1970 * 1000))"
        let body: [String: Any] = [
            "client_id": XunleiConst.appClientId,
            "action": action,
            "device_id": deviceId,
            "redirect_uri": "xlaccsdk01://xunlei.com/callback?state=harbor",
            "meta": [
                "client_version": XunleiConst.appVersion,
                "package_name": XunleiConst.appPackageName,
                "timestamp": ts,
                "captcha_sign": XunleiSign.captchaSign(deviceId: deviceId, timestamp: ts),
                "user_id": userId,
            ],
            "captcha_token": captchaToken,
        ]
        var req = URLRequest(url: URL(string: XunleiConst.authBase
                                        + "/v1/shield/captcha/init")!)
        req.httpMethod = "POST"
        req.setValue(XunleiConst.appUA, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Accept")
        req.setValue(XunleiConst.appClientId, forHTTPHeaderField: "X-Client-Id")
        if !deviceId.isEmpty {
            req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        }
        req.setValue(XunleiConst.appVersion, forHTTPHeaderField: "X-Client-Version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])

        do {
            let (data, response) = try await session.data(for: req)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                lastCaptchaError = "HTTP \(status)：\(safeReason(obj))"
                return ""
            }
            let token = str(obj, "captcha_token") ?? ""
            if token.isEmpty {
                lastCaptchaError = "服务端没有返回 captcha_token：\(safeReason(obj))"
            } else {
                lastCaptchaError = ""
            }
            return token
        } catch {
            lastCaptchaError = error.localizedDescription
            return ""
        }
    }

    /// 网页体系 captcha：让隐藏 WKWebView 打开官方站，由网页自己生成
    /// captcha_<clientId> 与 deviceid 后成对读回（见 XunleiLoginSheet.swift）。
    private func refreshWebCaptcha() async {
        let got = await XunleiWebCaptchaFetcher.shared.fetch(clientId: clientId)
        if let got = got {
            if !got.captcha.isEmpty { captchaToken = got.captcha }
            if !got.deviceId.isEmpty { deviceId = got.deviceId }
            if !got.altDeviceId.isEmpty { altDeviceId = got.altDeviceId }
            lastCaptchaError = ""
            persistCredential()
        } else if lastCaptchaError.isEmpty {
            lastCaptchaError = "网页未生成 captcha（可能登录态已失效）"
        }
    }

    // MARK: 令牌刷新

    private func refreshToken() async -> Bool {
        guard let cred = credential, !cred.refreshToken.isEmpty else {
            return false
        }
        var req = URLRequest(url: URL(string: XunleiConst.authBase + "/v1/auth/token")!)
        req.httpMethod = "POST"
        if isAppToken {
            // App 体系：表单 body + 安卓 UA + client_secret
            req.setValue(XunleiConst.appUA, forHTTPHeaderField: "User-Agent")
            req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Accept")
            req.setValue(XunleiConst.appClientId, forHTTPHeaderField: "X-Client-Id")
            if !deviceId.isEmpty {
                req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
            }
            req.setValue(XunleiConst.appVersion, forHTTPHeaderField: "X-Client-Version")
            req.setValue("application/x-www-form-urlencoded",
                         forHTTPHeaderField: "Content-Type")
            let form = [
                "client_id": XunleiConst.appClientId,
                "client_secret": XunleiConst.appClientSecret,
                "grant_type": "refresh_token",
                "refresh_token": cred.refreshToken,
            ]
            req.httpBody = form
                .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.value)" }
                .joined(separator: "&").data(using: .utf8)
        } else {
            // 网页体系：JSON body + 桌面 UA/client hints，不带 client_secret
            req.setValue(XunleiConst.desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            req.setValue(XunleiConst.origin, forHTTPHeaderField: "Origin")
            req.setValue(XunleiConst.referer, forHTTPHeaderField: "Referer")
            req.setValue(XunleiConst.webClientId, forHTTPHeaderField: "X-Client-Id")
            if !deviceId.isEmpty {
                req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
            }
            req.setValue(XunleiConst.desktopSecChUa, forHTTPHeaderField: "Sec-Ch-Ua")
            req.setValue("?0", forHTTPHeaderField: "Sec-Ch-Ua-Mobile")
            req.setValue("\"Windows\"", forHTTPHeaderField: "Sec-Ch-Ua-Platform")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "grant_type": "refresh_token",
                "client_id": XunleiConst.webClientId,
                "refresh_token": cred.refreshToken,
            ], options: [])
        }

        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return false }
        let access = str(obj, "access_token") ?? str(obj, "accessToken") ?? ""
        guard !access.isEmpty else { return false }
        var updated = cred
        updated.accessToken = access
        let refresh = str(obj, "refresh_token") ?? str(obj, "refreshToken") ?? ""
        if !refresh.isEmpty { updated.refreshToken = refresh }
        credential = updated
        persistCredential()
        return true
    }
}
