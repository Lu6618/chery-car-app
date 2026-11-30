import Foundation

/// 车模在线下载与本地缓存（v154，Lu 拍板与安卓版同口径）：模型不再
/// 内置进包，首次展示时从 CDN 下载到 Application Support/models/，
/// 校验字节数与期望值一致才算有效缓存，之后离线可用。CDN = Lu 的
/// GitHub 图床仓（Lu6618/tubiao）经自建 gh-proxy 反代的固定地址。
///
/// 状态模型：downloading / failed 是瞬时态（存 transient 字典，
/// @Published 驱动界面）；ready / missing 不存状态、每次由
/// phase(for:) 按磁盘缓存现查派生——文件被清/被下完，派生结果
/// 立刻跟着变，不会出现「状态说有、文件没了」的脱节。
/// 下载走默认 URLSession（前台会话）：任务不绑任何视图，离开
/// 首页照样下完；进度回调按整百分点节流后才发布，避免高频
/// 回调把订阅视图刷爆。
@MainActor
struct ModelDownloadError: Error { let message: String }

final class ModelStore: ObservableObject {
    static let shared = ModelStore()

    enum Phase: Equatable {
        case ready(URL)            // 缓存命中（大小已验），可直接加载
        case missing               // 无缓存、未在下载
        case downloading(Double)   // 0...1
        case failed(String)        // 失败原因（HTTP 状态 / 系统错误原文）
    }

    /// 瞬时态（只装 downloading / failed 两类）
    @Published private var transient: [CarModelKind: Phase] = [:]
    /// 缓存增删计数：ready 派生自磁盘、不经 transient，清除缓存 /
    /// 下载落盘时靠它触发订阅视图重算（值本身无意义）
    @Published private var cacheRevision = 0

    private var tasks: [CarModelKind: URLSessionDownloadTask] = [:]
    private let delegate = ModelDownloadDelegate()
    private lazy var session: URLSession = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        return URLSession(configuration: .default, delegate: delegate,
                          delegateQueue: q)
    }()

    /// taskIdentifier → 车型映射（delegate 回调在后台队列、控制
    /// 方法在 MainActor，两边都碰——独立成一把锁的小盒子，
    /// 本体只以 nonisolated let 持有它）
    private nonisolated let taskKinds = TaskKindMap()

    private init() {
        delegate.progressHandler = { [weak self] taskID, fraction in
            guard let self, let kind = self.taskKinds.kind(for: taskID) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 整百分点节流：同值不重复发布
                if case .downloading(let old) = self.transient[kind],
                   Int(old * 100) == Int(fraction * 100) { return }
                self.transient[kind] = .downloading(min(max(fraction, 0), 1))
            }
        }
        delegate.finishHandler = { [weak self] taskID, tempURL, response in
            guard let self, let kind = self.taskKinds.kind(for: taskID) else { return }
            // 同步搬运 + 校验：didFinishDownloadingTo 返回后临时
            // 文件即被系统删除，搬运必须赶在回调返回前完成
            let result = Self.storeDownloadedFile(tempURL, for: kind,
                                                  response: response)
            Task { @MainActor [weak self] in
                self?.downloadFinished(taskID: taskID, kind: kind, result: result)
            }
        }
        delegate.errorHandler = { [weak self] taskID, error in
            guard let self, let kind = self.taskKinds.kind(for: taskID) else { return }
            let msg = error.localizedDescription
            Task { @MainActor [weak self] in
                self?.downloadFinished(taskID: taskID, kind: kind,
                                       result: .failure(ModelDownloadError(message: msg)))
            }
        }
    }

    // MARK: 状态派生

    /// 当前阶段：缓存命中优先派生 ready；其次看瞬时态；都没有 = missing
    func phase(for kind: CarModelKind) -> Phase {
        _ = cacheRevision  // 订阅依赖登记（ready 派生靠它触发重算）
        if let url = Self.cachedFileURL(for: kind) { return .ready(url) }
        return transient[kind] ?? .missing
    }

    // MARK: 下载控制

    /// 确保可用：已缓存 / 正在下载都直接返回，否则开始下载。
    /// 展示入口（首页、空调页、姿态页）的统一触发口
    func ensure(_ kind: CarModelKind) {
        guard Self.cachedFileURL(for: kind) == nil else { return }
        guard tasks[kind] == nil else { return }
        startDownload(kind)
    }

    /// 开始 / 重试下载（失败态调用即重试；已在下载则忽略）
    func startDownload(_ kind: CarModelKind) {
        guard tasks[kind] == nil else { return }
        transient[kind] = .downloading(0)
        let task = session.downloadTask(with: kind.remoteURL)
        tasks[kind] = task
        taskKinds.set(kind, for: task.taskIdentifier)
        task.resume()
    }

    /// 清除某车型缓存（设置页缓存管理）：下载中先取消任务，
    /// 再删文件并清瞬时态，派生阶段随即回到 missing
    func clearCache(_ kind: CarModelKind) {
        if let task = tasks[kind] {
            task.cancel()
            tasks[kind] = nil
            taskKinds.remove(taskID: task.taskIdentifier)
        }
        try? FileManager.default.removeItem(at: Self.cacheFileURL(for: kind))
        transient[kind] = nil
        cacheRevision += 1
    }

    private func downloadFinished(taskID: Int, kind: CarModelKind,
                                  result: Result<URL, ModelDownloadError>) {
        taskKinds.remove(taskID: taskID)
        tasks[kind] = nil
        switch result {
        case .success:
            transient[kind] = nil       // 派生随即给出 .ready
        case .failure(let err):
            // 只认「下载中」期间到达的失败：清除缓存会先把瞬时态
            // 清掉，陈旧的失败回调不得把已清状态又写回失败
            if case .downloading = transient[kind] {
                transient[kind] = .failed(err.message)
            }
        }
        cacheRevision += 1
    }

    // MARK: 缓存目录与校验（nonisolated：纯文件系统操作，任意线程可调）

    /// 缓存目录：Application Support/models/（不存在即建）
    nonisolated static func cacheDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir,
                                                 withIntermediateDirectories: true)
        return dir
    }

    /// 某车型缓存文件的目标路径（命中与否另查）
    nonisolated static func cacheFileURL(for kind: CarModelKind) -> URL {
        cacheDirectory().appendingPathComponent(kind.cacheFileName)
    }

    /// 缓存命中判定：文件存在且字节数与期望值完全一致才算命中；
    /// 大小不符视为损坏/残缺，删掉并报未命中（下次走重新下载）
    nonisolated static func cachedFileURL(for kind: CarModelKind) -> URL? {
        let url = cacheFileURL(for: kind)
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        guard size.intValue == kind.expectedBytes else {
            try? fm.removeItem(at: url)
            return nil
        }
        return url
    }

    /// 下载落盘（delegate 队列同步执行）：先查 HTTP 状态，再搬到
    /// 缓存目标路径，最后按期望字节数校验——不符删文件并报错
    nonisolated static func storeDownloadedFile(
        _ tempURL: URL, for kind: CarModelKind,
        response: URLResponse?) -> Result<URL, ModelDownloadError> {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            return .failure(ModelDownloadError(message: "服务器返回 \(http.statusCode)"))
        }
        let dest = cacheFileURL(for: kind)
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: tempURL, to: dest)
        } catch {
            return .failure(ModelDownloadError(message: error.localizedDescription))
        }
        guard let attrs = try? fm.attributesOfItem(atPath: dest.path),
              let size = attrs[.size] as? NSNumber,
              size.intValue == kind.expectedBytes else {
            try? fm.removeItem(at: dest)
            return .failure(ModelDownloadError(message: "下载不完整，请重试"))
        }
        return .success(dest)
    }
}

/// URLSession 下载代理（独立对象：回调在 session 的 delegate
/// 串行队列上，与 ModelStore 的 MainActor 隔离分开；落盘搬运经
/// finishHandler 同步执行，进度/错误只转发原始数据）
private final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    var progressHandler: ((Int, Double) -> Void)?
    /// (taskIdentifier, 临时文件, 响应)：同步回调，返回前临时文件必须被搬走
    var finishHandler: ((Int, URL, URLResponse?) -> Void)?
    var errorHandler: ((Int, Error) -> Void)?

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progressHandler?(downloadTask.taskIdentifier,
                         Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        finishHandler?(downloadTask.taskIdentifier, location,
                       downloadTask.response)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        // 取消（清除缓存时主动 cancel）不算失败，不转发
        guard let error,
              (error as NSError).code != NSURLErrorCancelled else { return }
        errorHandler?(task.taskIdentifier, error)
    }
}

/// taskIdentifier → 车型映射（NSLock 保护，跨队列存取；
/// 内部同步齐全故 @unchecked Sendable）
private final class TaskKindMap: @unchecked Sendable {
    private let lock = NSLock()
    private var map: [Int: CarModelKind] = [:]

    func set(_ kind: CarModelKind, for taskID: Int) {
        lock.lock()
        map[taskID] = kind
        lock.unlock()
    }

    func kind(for taskID: Int) -> CarModelKind? {
        lock.lock()
        defer { lock.unlock() }
        return map[taskID]
    }

    func remove(taskID: Int) {
        lock.lock()
        map[taskID] = nil
        lock.unlock()
    }
}
