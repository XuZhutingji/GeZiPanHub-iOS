import Foundation
import Combine

/// 多连接下载中心：分段、断点续传、暂停/继续、持久化。
/// 所有可变状态只在主线程改，网络回调统一派回主线程；
/// 数据先在内存攒满 512KB 再派到串行 IO 队列落盘，主线程不做 seek/write，
/// 避免高连接数时写盘把界面和回调一起拖慢。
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
        /// 本段已接收字节（含内存缓冲里还没落盘的）
        var written: Int64 = 0
        var handle: FileHandle?
        /// 待落盘缓冲：攒满 flushThreshold 才写一次
        var buffer = Data()
        /// 缓冲起始偏移 = segment.start + written - buffer.count，flush 时算
        var segmentStart: Int64 = 0
        /// IO 队列写失败原因（ioQueue 写、主线程在 ioQueue.sync 后读）
        var ioError: String?

        init(itemID: UUID, segment: Int) {
            self.itemID = itemID
            self.segment = segment
        }
    }

    /// 写盘串行队列：所有 seek+write 在这里排队，同一文件句柄不会并发 seek
    private let ioQueue = DispatchQueue(label: "gezi.download.io", qos: .userInitiated)
    private static let flushThreshold = 512 * 1024
    /// 响应状态不对（403/链接过期/服务器忽略 Range）时记录原因，
    /// didComplete 拿到 cancelled 错误时优先报这个
    private var responseErrors: [Int: String] = [:]
    private let responseErrorLock = NSLock()
    /// 每段失败自动重试次数（内存态，重启后重新计）
    private var retryCounts: [UUID: [Int: Int]] = [:]
    /// 段重试退避截止时间，schedule 跳过还没到时间的段
    private var retryAfter: [UUID: [Int: Date]] = [:]
    /// 速度平滑后的显示值（EMA），避免 0.5 秒采样跳来跳去
    private var smoothedSpeeds: [UUID: Double] = [:]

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
        // 默认 16 路：网盘 CDN 多为单连接限速，8 路在迅雷上实测只有约 700KB/s；
        // 配合小块动态调度，慢连接只拖自己那一小块，不拖整段。
        return value > 0 ? value : 16
    }

    // MARK: 初始化

    override private init() {
        super.init()
        delegateQueue.maxConcurrentOperationCount = 1
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        // 关键：默认每 host 连接上限只有个位数，16 个任务会被 URLSession
        // 自己排队，实际并发远低于设置值。放宽到 32 让设置真生效。
        config.httpMaximumConnectionsPerHost = 32
        config.waitsForConnectivity = false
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
        // 先把各段已接收进度落盘并记进 segments 再取消，
        // 否则继续时整段从头下（旧版就是这个毛病）
        persistContextProgress(id: id)
        cancelTasks(of: id)
        closeHandle(id)
        save()
    }

    func resume(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].status == .finished { return }
        if !(activeTaskIDs[id] ?? []).isEmpty {
            items[index].status = .running
            return
        }
        retryCounts[id] = nil
        retryAfter[id] = nil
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

    /// 分段规划：不再是「连接数 = 段数、每段几十 MB」，
    /// 而是切成连接数约 12 倍的小块（单块 1~8MB，总段数封顶 2048），
    /// schedule 按空闲连接数逐块派发——哪条连接快哪条多干，
    /// 慢连接最多拖住一小块，尾部不会剩一条连接慢慢磨几十 MB。
    /// Segment 结构不变，旧任务的持久化数据照样能读（见 splitRemaining）。
    private func makePlan(total: Int64, connections: Int) -> [Segment] {
        guard total > 0 else {
            return [Segment(start: 0, end: -1, done: 0, completed: false)]
        }
        if connections <= 1 || total <= 2 * 1024 * 1024 {
            return [Segment(start: 0, end: total - 1, done: 0, completed: false)]
        }
        let desired = max(connections * 12, connections)
        var chunk = total / Int64(desired)
        chunk = max(1 * 1024 * 1024, min(8 * 1024 * 1024, chunk))
        // 段数封顶：超大文件把块放大，避免持久化 JSON 和调度扫描爆炸
        let minChunkForCap = (total + 2047) / 2048
        if chunk < minChunkForCap { chunk = minChunkForCap }
        var list: [Segment] = []
        var start: Int64 = 0
        while start < total {
            let end = min(total - 1, start + chunk - 1)
            list.append(Segment(start: start, end: end, done: 0, completed: false))
            start = end + 1
        }
        return list
    }

    /// 旧任务（大段规划）恢复时把未完成的大段剩余部分切小，
    /// 这样进行中的任务升级后也能吃满新连接数，不用删了重下。
    /// 已下载部分原样保留为一个 completed 段，范围不重叠不缺口，
    /// doneBytes 计算与断点位置都不变。只在没有活跃任务时调用。
    private func splitRemaining(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard (activeTaskIDs[id] ?? []).isEmpty else { return }
        let total = items[index].totalBytes
        guard total > 0 else { return }
        let chunk: Int64 = 4 * 1024 * 1024
        var changed = false
        var out: [Segment] = []
        for seg in items[index].segments {
            if seg.completed || seg.length <= chunk {
                out.append(seg)
                continue
            }
            let remaining = seg.length - seg.done
            if remaining <= chunk {
                out.append(seg)
                continue
            }
            changed = true
            if seg.done > 0 {
                out.append(Segment(start: seg.start,
                                   end: seg.start + seg.done - 1,
                                   done: seg.done, completed: true))
            }
            var start = seg.start + seg.done
            while start <= seg.end {
                let end = min(seg.end, start + chunk - 1)
                out.append(Segment(start: start, end: end, done: 0, completed: false))
                start = end + 1
            }
        }
        if changed {
            items[index].segments = out
            save()
        }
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
        if !(activeTaskIDs[id] ?? []).isEmpty { return }
        splitRemaining(id: id)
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

        let activeSegments = Set(contexts.values.filter { $0.itemID == id }.map { $0.segment })
        let now = Date()
        var launched = false
        for segIndex in items[index].segments.indices {
            if slots <= 0 { break }
            if items[index].segments[segIndex].completed { continue }
            if activeSegments.contains(segIndex) { continue }
            if let until = retryAfter[id]?[segIndex], until > now { continue }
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
        task.priority = URLSessionTask.highPriority
        // 响应校验靠这个标记：带 Range 的段必须回 206，
        // 回 200 说明服务器忽略了 Range，写下去会把文件写坏
        task.taskDescription = seg.end >= 0 ? "range" : "full"
        let ctx = TaskContext(itemID: id, segment: segment)
        ctx.handle = handles[id]
        ctx.written = seg.done
        ctx.segmentStart = seg.start
        contexts[task.taskIdentifier] = ctx
        tasks[task.taskIdentifier] = task
        activeTaskIDs[id, default: []].append(task.taskIdentifier)
        task.resume()
    }

    private func finish(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        ioQueue.sync {} // 等缓冲写全部落盘再关句柄/移文件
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
        persistContextProgress(id: id)
        cancelTasks(of: id)
        closeHandle(id)
        save()
    }

    /// 把某任务所有活跃段的已接收字节刷盘并写回 segments.done，
    /// 暂停/失败后继续下载能从断点接着下，而不是整段重来。
    private func persistContextProgress(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        for ctx in contexts.values where ctx.itemID == id {
            flush(ctx)
            let segIndex = ctx.segment
            if items[index].segments.indices.contains(segIndex) {
                let seg = items[index].segments[segIndex]
                items[index].segments[segIndex].done = min(ctx.written, seg.length)
                if seg.length > 0 && ctx.written >= seg.length {
                    items[index].segments[segIndex].completed = true
                }
            }
        }
        ioQueue.sync {}
    }

    /// 把 ctx 缓冲派到 IO 队列落盘（seek+write 在串行队列里原子执行）
    private func flush(_ ctx: TaskContext) {
        guard !ctx.buffer.isEmpty, let handle = ctx.handle else { return }
        let chunk = ctx.buffer
        let offset = ctx.segmentStart + ctx.written - Int64(chunk.count)
        ctx.buffer = Data()
        ioQueue.async {
            do {
                try handle.seek(toOffset: UInt64(offset))
                try handle.write(contentsOf: chunk)
            } catch {
                ctx.ioError = error.localizedDescription
            }
        }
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
        ioQueue.sync {}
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
            let instant = Double(max(0, bytes - previous)) / elapsed
            // EMA 平滑：0.5 秒采样本身抖动大，直接显示会忽高忽低
            let old = smoothedSpeeds[id] ?? instant
            let smoothed = old * 0.65 + instant * 0.35
            if smoothed > 1 {
                smoothedSpeeds[id] = smoothed
                newSpeeds[id] = smoothed
            } else {
                smoothedSpeeds[id] = nil
            }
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

    // MARK: 数据落盘（主线程攒缓冲，IO 队列写盘）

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
        ctx.buffer.append(chunk)
        ctx.written += Int64(chunk.count)
        rawProgress[ctx.itemID] = (rawProgress[ctx.itemID] ?? 0) + Int64(chunk.count)
        if ctx.buffer.count >= Self.flushThreshold {
            flush(ctx)
        }
        // 写失败在段结束/暂停时 ioQueue.sync 后统一检查，避免跨线程读 ioError
    }

    fileprivate func applyFinish(taskIdentifier: Int, error: Error?) {
        guard let ctx = contexts[taskIdentifier] else { return }
        let itemID = ctx.itemID
        let segIndex = ctx.segment
        contexts[taskIdentifier] = nil
        tasks[taskIdentifier] = nil
        activeTaskIDs[itemID]?.removeAll { $0 == taskIdentifier }
        responseErrorLock.lock()
        let responseError = responseErrors.removeValue(forKey: taskIdentifier)
        responseErrorLock.unlock()

        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        if items[index].status == .paused { return }

        // 先把这一段的缓冲刷完并等落盘，done 才算数
        flush(ctx)
        ioQueue.sync {}
        if let ioError = ctx.ioError {
            fail(id: itemID, message: "写文件失败：\(ioError)")
            return
        }

        let seg = items[index].segments[segIndex]
        let incomplete = seg.length > 0 && ctx.written < seg.length
        if error != nil || responseError != nil || incomplete {
            if let nsError = error as NSError?,
               nsError.domain == NSURLErrorDomain,
               nsError.code == NSURLErrorCancelled,
               responseError == nil {
                return // 主动暂停/删除触发的取消，进度已在 pause 里落盘
            }
            // 记下断点，单段失败先自动重试（换一条连接接着下剩余部分），
            // 不再像旧版那样一段出错整任务陪葬
            items[index].segments[segIndex].done = min(ctx.written, seg.length)
            let retries = (retryCounts[itemID]?[segIndex] ?? 0) + 1
            retryCounts[itemID, default: [:]][segIndex] = retries
            if retries <= 4 && items[index].status == .running {
                save()
                let delay = Double(retries) // 1/2/3/4 秒退避
                retryAfter[itemID, default: [:]][segIndex] = Date().addingTimeInterval(delay)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.schedule(id: itemID)
                }
                // 其他空闲连接先去下别的块，别干等这一段退避
                schedule(id: itemID)
                return
            }
            let reason = responseError
                ?? (error as NSError?)?.localizedDescription
                ?? "连接提前结束"
            fail(id: itemID, message: "下载中断：\(reason)")
            return
        }

        retryCounts[itemID]?[segIndex] = nil
        retryAfter[itemID]?[segIndex] = nil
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

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let wantsRange = dataTask.taskDescription == "range"
        let ok = wantsRange ? status == 206 : (status == 200 || status == 206)
        if ok {
            completionHandler(.allow)
        } else {
            // 403/404 多半是直链过期；带 Range 回 200 是服务器忽略分段。
            // 这两种都不能把响应体当文件数据写进去，取消并走重试/报错。
            let reason = wantsRange && status == 200
                ? "服务器不支持分段下载（回了整文件）"
                : "直链失效或被拦截（HTTP \(status)），请重新解析后再下"
            responseErrorLock.lock()
            responseErrors[dataTask.taskIdentifier] = reason
            responseErrorLock.unlock()
            completionHandler(.cancel)
        }
    }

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
