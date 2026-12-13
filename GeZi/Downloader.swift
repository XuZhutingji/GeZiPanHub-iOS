import Foundation
import Combine

/// 多连接下载中心：分段、断点续传、暂停/继续、持久化。
/// 所有可变状态只在主线程改，网络回调统一派回主线程。
final class DownloadCenter: NSObject, ObservableObject {

    static let shared = DownloadCenter()

    @Published var items: [DownloadItem] = []
    @Published var progressBytes: [UUID: Int64] = [:]
    @Published var speeds: [UUID: Double] = [:]
    @Published var alert: String = ""

    private var session: URLSession!
    private let delegateQueue = OperationQueue()

    private final class TaskContext {
        let itemID: UUID
        let segment: Int
        var written: Int64 = 0
        var handle: FileHandle?

        init(itemID: UUID, segment: Int) {
            self.itemID = itemID
            self.segment = segment
        }
    }

    private var contexts: [Int: TaskContext] = [:]
    private var tasks: [Int: URLSessionDataTask] = [:]
    private var activeTaskIDs: [UUID: [Int]] = [:]
    private var rawProgress: [UUID: Int64] = [:]
    private var handles: [UUID: FileHandle] = [:]
    private var lastSample = Date()
    private var lastBytes: [UUID: Int64] = [:]
    private var timer: Timer?

    // MARK: 目录

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var downloadDir: URL {
        let url = documents.appendingPathComponent("下载", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var partsDir: URL {
        let url = documents.appendingPathComponent("分段临时文件", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var storeURL: URL {
        documents.appendingPathComponent("下载任务.json")
    }

    var connections: Int {
        let value = UserDefaults.standard.integer(forKey: "gezi.connections")
        return value > 0 ? value : 8
    }

    // MARK: 初始化

    override private init() {
        super.init()
        delegateQueue.maxConcurrentOperationCount = 1
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Cookie 由我们自己按账号显式写进请求头，别让 URLSession 再叠一份游客 Cookie
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    // MARK: 对外操作

    @MainActor
    func create(info: PanAPI.DownloadInfo, ref: ShareRef,
                storedId: String? = nil) async throws -> UUID {
        let profile = PanProfile.of(ref.pan)
        let probe = try? await probe(urlString: info.url, profile: profile)
        let supportsRange = probe?.supportsRange ?? false
        var total = info.size
        if let probed = probe?.total, probed > 0 { total = probed }
        let name = FileNames.sanitize(info.name)
        let partName = UUID().uuidString + ".part"
        let fileURL = partsDir.appendingPathComponent(partName)
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        let plan = makePlan(total: total, connections: supportsRange ? connections : 1)

        let item = DownloadItem(
            id: UUID(),
            name: name,
            urlString: info.url,
            referer: profile.referer,
            userAgent: profile.userAgent,
            totalBytes: total,
            segments: plan,
            status: .waiting,
            partName: partName,
            message: "",
            createdAt: Date(),
            pan: ref.pan.rawValue,
            storedId: storedId
        )
        items.insert(item, at: 0)
        rawProgress[item.id] = 0
        progressBytes[item.id] = 0
        save()
        start(id: item.id)
        return item.id
    }

    func pause(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].status == .finished { return }
        items[index].status = .paused
        cancelTasks(of: id)
        closeHandle(id)
        save()
    }

    func resume(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].status == .finished { return }
        items[index].status = .waiting
        items[index].message = ""
        start(id: id)
    }

    func remove(id: UUID) {
        cancelTasks(of: id)
        closeHandle(id)
        if let index = items.firstIndex(where: { $0.id == id }) {
            cleanupStoredCopy(items[index])
            let part = partsDir.appendingPathComponent(items[index].partName)
            try? FileManager.default.removeItem(at: part)
            items.remove(at: index)
        }
        rawProgress[id] = nil
        progressBytes[id] = nil
        speeds[id] = nil
        save()
    }

    func clearFinished() {
        let finished = items.filter { $0.status == .finished }
        for item in finished { remove(id: item.id) }
    }

    /// 清理迅雷为取直链转存的副本（完成/删除任务时）。
    /// 失败不清理：续传还要靠源文件回源，删了就下不动了。
    private func cleanupStoredCopy(_ item: DownloadItem) {
        guard item.pan == PanKind.xunlei.rawValue,
              let storedId = item.storedId, !storedId.isEmpty else { return }
        Task { await XunleiAPI.shared.cleanupStored([storedId]) }
    }

    // MARK: 规划

    private func makePlan(total: Int64, connections: Int) -> [Segment] {
        guard total > 0 else {
            return [Segment(start: 0, end: -1, done: 0, completed: false)]
        }
        let unit: Int64 = 2 * 1024 * 1024
        var count = max(1, connections)
        if total < unit { count = 1 }
        let maxBySize = Int(max(1, total / unit))
        count = min(count, maxBySize)
        let size = total / Int64(count)
        var list: [Segment] = []
        var start: Int64 = 0
        for i in 0..<count {
            let end = (i == count - 1) ? total - 1 : (start + size - 1)
            list.append(Segment(start: start, end: end, done: 0, completed: false))
            start = end + 1
        }
        return list
    }

    private static let probeSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }()

    private struct ProbeResult {
        var total: Int64
        var supportsRange: Bool
    }

    private func probe(urlString: String, profile: PanProfile) async throws -> ProbeResult {
        guard let url = URL(string: urlString) else { throw PanError(message: "直链不是有效地址") }
        var req = URLRequest(url: url)
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(profile.referer, forHTTPHeaderField: "Referer")
        // Cookie 是夸克/UC 的登录态，迅雷直链不带（带错身份反而被拦）
        if profile.apiBase != XunleiConst.apiBase {
            let cookie = PanAPI.shared.cookieText
            if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        }
        req.timeoutInterval = 20
        let (_, response) = try await DownloadCenter.probeSession.data(for: req)
        guard let http = response as? HTTPURLResponse else { return ProbeResult(total: 0, supportsRange: false) }
        var total: Int64 = 0
        if let range = http.value(forHTTPHeaderField: "Content-Range"), let slash = range.lastIndex(of: "/") {
            let text = String(range[range.index(after: slash)...])
            total = Int64(text) ?? 0
        }
        if total == 0 && http.statusCode == 200 && http.expectedContentLength > 0 {
            total = http.expectedContentLength
        }
        return ProbeResult(total: total, supportsRange: http.statusCode == 206 && total > 0)
    }

    // MARK: 开始 / 调度

    private func start(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].status == .finished { return }
        items[index].status = .running
        rawProgress[id] = items[index].doneBytes
        openHandle(id)
        schedule(id: id)
    }

    private func schedule(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard items[index].status == .running else { return }
        let running = activeTaskIDs[id]?.count ?? 0
        var slots = connections - running
        if slots <= 0 { return }

        var launched = false
        for segIndex in items[index].segments.indices {
            if slots <= 0 { break }
            if items[index].segments[segIndex].completed { continue }
            if isSegmentActive(id: id, segment: segIndex) { continue }
            launch(id: id, segment: segIndex, seg: items[index].segments[segIndex])
            slots -= 1
            launched = true
        }
        if !launched && (activeTaskIDs[id]?.count ?? 0) == 0 {
            if items[index].segments.allSatisfy({ $0.completed }) {
                finish(id: id)
            }
        }
    }

    private func isSegmentActive(id: UUID, segment: Int) -> Bool {
        for ctx in contexts.values where ctx.itemID == id && ctx.segment == segment { return true }
        return false
    }

    private func launch(id: UUID, segment: Int, seg: Segment) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        guard let url = URL(string: item.urlString) else {
            fail(id: id, message: "直链不是有效地址")
            return
        }
        var req = URLRequest(url: url)
        req.setValue(item.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(item.referer, forHTTPHeaderField: "Referer")
        if item.pan != PanKind.xunlei.rawValue {
            let cookie = PanAPI.shared.cookieText
            if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        }
        req.timeoutInterval = 30
        if seg.end >= 0 {
            req.setValue("bytes=\(seg.start + seg.done)-\(seg.end)", forHTTPHeaderField: "Range")
        }

        let task = session.dataTask(with: req)
        let ctx = TaskContext(itemID: id, segment: segment)
        ctx.handle = handles[id]
        ctx.written = seg.done
        contexts[task.taskIdentifier] = ctx
        tasks[task.taskIdentifier] = task
        activeTaskIDs[id, default: []].append(task.taskIdentifier)
        task.resume()
    }

    private func finish(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        closeHandle(id)
        let partURL = partsDir.appendingPathComponent(items[index].partName)
        let target = FileNames.unique(in: downloadDir, name: items[index].name)
        do {
            try FileManager.default.moveItem(at: partURL, to: target)
            items[index].status = .finished
            items[index].message = ""
            // 下载完成才清理迅雷转存副本：提前删会让 CDN 回源 503
            cleanupStoredCopy(items[index])
            items[index].storedId = nil
            rawProgress[id] = items[index].totalBytes > 0 ? items[index].totalBytes : items[index].doneBytes
        } catch {
            items[index].status = .failed
            items[index].message = "写入失败：\(error.localizedDescription)"
        }
        activeTaskIDs[id] = []
        save()
    }

    private func fail(id: UUID, message: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = .failed
        items[index].message = message
        cancelTasks(of: id)
        closeHandle(id)
        save()
    }

    // MARK: 文件句柄

    private func openHandle(_ id: UUID) {
        guard handles[id] == nil, let index = items.firstIndex(where: { $0.id == id }) else { return }
        let url = partsDir.appendingPathComponent(items[index].partName)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        if let handle = try? FileHandle(forUpdating: url) {
            if items[index].totalBytes > 0 {
                try? handle.truncate(atOffset: UInt64(items[index].totalBytes))
            }
            handles[id] = handle
        }
    }

    private func closeHandle(_ id: UUID) {
        if let handle = handles[id] {
            try? handle.synchronize()
            try? handle.close()
        }
        handles[id] = nil
    }

    private func cancelTasks(of id: UUID) {
        for tid in activeTaskIDs[id] ?? [] {
            tasks[tid]?.cancel()
            tasks[tid] = nil
            contexts[tid] = nil
        }
        activeTaskIDs[id] = []
    }

    // MARK: 计速

    private func tick() {
        let now = Date()
        let elapsed = max(0.001, now.timeIntervalSince(lastSample))
        var newSpeeds: [UUID: Double] = [:]
        for (id, bytes) in rawProgress {
            let previous = lastBytes[id] ?? bytes
            let delta = Double(bytes - previous)
            if delta > 0 { newSpeeds[id] = delta / elapsed }
        }
        lastBytes = rawProgress
        lastSample = now
        speeds = newSpeeds
        progressBytes = rawProgress
    }

    // MARK: 持久化

    private func save() {
        let snapshot = items
        let url = storeURL
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let saved = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return }
        var list = saved
        for i in list.indices where list[i].status == .running || list[i].status == .waiting {
            list[i].status = .paused
            list[i].message = "上次没下完，点「继续」接着下"
        }
        items = list
        for item in list { rawProgress[item.id] = item.doneBytes }
        progressBytes = rawProgress
    }

    // MARK: 数据落盘（主线程）

    fileprivate func applyData(_ data: Data, taskIdentifier: Int) {
        guard let ctx = contexts[taskIdentifier] else { return }
        guard let index = items.firstIndex(where: { $0.id == ctx.itemID }) else { return }
        let seg = items[index].segments[ctx.segment]
        var chunk = data
        let remaining = seg.length - ctx.written
        if seg.length > 0 {
            if remaining <= 0 { return }
            if Int64(chunk.count) > remaining { chunk = chunk.prefix(Int(remaining)) }
        }
        if let handle = ctx.handle {
            do {
                try handle.seek(toOffset: UInt64(seg.start + ctx.written))
                try handle.write(contentsOf: chunk)
            } catch {
                fail(id: ctx.itemID, message: "写文件失败：\(error.localizedDescription)")
                return
            }
        }
        ctx.written += Int64(chunk.count)
        rawProgress[ctx.itemID] = (rawProgress[ctx.itemID] ?? 0) + Int64(chunk.count)
    }

    fileprivate func applyFinish(taskIdentifier: Int, error: Error?) {
        guard let ctx = contexts[taskIdentifier] else { return }
        let itemID = ctx.itemID
        let segIndex = ctx.segment
        contexts[taskIdentifier] = nil
        tasks[taskIdentifier] = nil
        activeTaskIDs[itemID]?.removeAll { $0 == taskIdentifier }

        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        if items[index].status == .paused { return }

        if let error = error as NSError? {
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
            items[index].status = .failed
            items[index].message = "下载中断：\(error.localizedDescription)"
            cancelTasks(of: itemID)
            closeHandle(itemID)
            save()
            return
        }

        let seg = items[index].segments[segIndex]
        items[index].segments[segIndex].done = ctx.written
        if seg.length > 0 {
            items[index].segments[segIndex].completed = ctx.written >= seg.length
        } else {
            items[index].segments[segIndex].completed = true
            items[index].totalBytes = ctx.written
        }

        if items[index].segments.allSatisfy({ $0.completed }) {
            finish(id: itemID)
        } else {
            save()
            schedule(id: itemID)
        }
    }
}

// MARK: - 会话回调

extension DownloadCenter: URLSessionDataDelegate {

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let tid = dataTask.taskIdentifier
        DispatchQueue.main.async { [weak self] in
            self?.applyData(data, taskIdentifier: tid)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let tid = task.taskIdentifier
        DispatchQueue.main.async { [weak self] in
            self?.applyFinish(taskIdentifier: tid, error: error)
        }
    }
}
