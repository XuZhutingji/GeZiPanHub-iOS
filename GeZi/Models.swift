import Foundation

// MARK: - 网盘

enum PanKind: String, Codable, CaseIterable, Identifiable {
    case quark
    case uc
    case aliyun
    case xunlei

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quark: return "夸克网盘"
        case .uc: return "UC 网盘"
        case .aliyun: return "阿里云盘"
        case .xunlei: return "迅雷云盘"
        }
    }

    var shortTitle: String {
        switch self {
        case .quark: return "夸克"
        case .uc: return "UC"
        case .aliyun: return "阿里"
        case .xunlei: return "迅雷"
        }
    }

    /// 已接入下载的网盘（阿里待移植，识别后先复制链接）。
    var isSupported: Bool {
        switch self {
        case .quark, .uc, .xunlei: return true
        case .aliyun: return false
        }
    }

    var accent: UInt32 {
        switch self {
        case .quark: return 0x2F6BFF
        case .uc: return 0xF06422
        case .aliyun: return 0x8E72FF
        case .xunlei: return 0x1E90FF
        }
    }
}

// MARK: - 分享链接

struct ShareRef: Codable, Equatable {
    var pan: PanKind
    var pwdId: String
    var passcode: String
    var startFid: String
    var raw: String
}

// MARK: - 分享内的条目

struct CloudEntry: Identifiable, Equatable {
    var id: String          // fid
    var name: String
    var size: Int64
    var isDir: Bool
    var token: String       // share_fid_token
    /// 分享条目自带的直链（迅雷 web_content_link / link.url），无则为空
    var directUrl: String = ""
}

// MARK: - 下载任务

enum DownloadStatus: String, Codable {
    case waiting
    case running
    case paused
    case finished
    case failed
}

struct Segment: Codable, Equatable {
    var start: Int64
    var end: Int64          // 含端点
    var done: Int64         // 已写入字节数
    var completed: Bool

    var currentOffset: Int64 { start + done }
    var length: Int64 { end - start + 1 }
}

struct DownloadItem: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var urlString: String
    var referer: String
    var userAgent: String
    var totalBytes: Int64
    var segments: [Segment]
    var status: DownloadStatus
    var partName: String
    var message: String
    var createdAt: Date
    /// 来源网盘（PanKind.rawValue），决定下载时带哪家的 Cookie/UA
    var pan: String?
    /// 迅雷转存副本 id，下载完成/删除任务时清理；其他盘为 nil
    var storedId: String?

    var doneBytes: Int64 {
        var sum: Int64 = 0
        for seg in segments {
            sum += seg.completed ? seg.length : min(seg.done, seg.length)
        }
        return min(sum, totalBytes > 0 ? totalBytes : sum)
    }

    var progress: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(doneBytes) / Double(totalBytes))
    }

    var displaySize: String {
        totalBytes > 0 ? ByteText.string(totalBytes) : "未知大小"
    }
}

// MARK: - 本地文件

struct LocalFile: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var url: URL
    var size: Int64
    var isDirectory: Bool
}

// MARK: - 小工具

enum ByteText {
    static func string(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(bytes) / 1024
        var index = 0
        while value >= 1024 && index < units.count - 1 {
            value /= 1024
            index += 1
        }
        return String(format: value >= 100 ? "%.0f %@" : "%.1f %@", value, units[index])
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        string(Int64(bytesPerSecond)) + "/s"
    }
}

enum FileNames {
    static func sanitize(_ name: String) -> String {
        var text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let bad: [Character] = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "\n", "\r", "\t"]
        for ch in bad { text = text.replacingOccurrences(of: String(ch), with: "_") }
        if text.isEmpty { text = "未命名" }
        if text.count > 120 { text = String(text.prefix(120)) }
        return text
    }

    static func unique(in folder: URL, name: String) -> URL {
        var target = folder.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: target.path) { return target }
        let ext = target.pathExtension
        let base = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var index = 2
        while true {
            let candidate = ext.isEmpty ? "\(base)(\(index))" : "\(base)(\(index)).\(ext)"
            target = folder.appendingPathComponent(candidate)
            if !FileManager.default.fileExists(atPath: target.path) { return target }
            index += 1
        }
    }
}
