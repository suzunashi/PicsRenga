import Foundation

/// 裏で画像を読み込む係。同じ画像の依頼はまとめ、いま見ている画像を先読みより優先する。
/// request / preload / cancel はメインスレッドから呼ぶ。
public final class KeyedLoader<Value: AnyObject> {
    public final class Ticket {
        fileprivate let key: String
        fileprivate let id = UUID()
        fileprivate init(key: String) { self.key = key }
    }

    private final class Job {
        let operation = BlockOperation()
        var handlers: [UUID: (Value?) -> Void] = [:]
    }

    private let memory = NSCache<NSString, Value>()
    private let local = OperationQueue()
    private let remote = OperationQueue()
    private var jobs: [String: Job] = [:]
    private let preloadQoS: QualityOfService
    private let cost: (Value) -> Int
    private let work: (ImageFile) -> Value?

    public init(memoryLimit: Int, localThreads: Int, remoteThreads: Int, preloadQoS: QualityOfService = .userInitiated,
                cost: @escaping (Value) -> Int, work: @escaping (ImageFile) -> Value?) {
        memory.totalCostLimit = memoryLimit
        local.maxConcurrentOperationCount = localThreads
        remote.maxConcurrentOperationCount = remoteThreads
        self.preloadQoS = preloadQoS
        self.cost = cost
        self.work = work
    }

    public func cached(_ file: ImageFile) -> Value? { memory.object(forKey: file.key as NSString) }

    /// isSaved は、縮小画像が手元に保存済みと見込めるとき。NASの読み込みの順番待ちに並ばせない。
    @discardableResult
    public func request(_ file: ImageFile, isSaved: Bool = false, handler: @escaping (Value?) -> Void) -> Ticket {
        let ticket = Ticket(key: file.key)
        if let value = cached(file) { handler(value); return ticket }
        let job = jobs[file.key] ?? start(file, priority: .veryHigh, isSaved: isSaved)
        if !job.operation.isExecuting {
            job.operation.queuePriority = .veryHigh
            job.operation.qualityOfService = .userInitiated
        }
        job.handlers[ticket.id] = handler
        return ticket
    }

    public func cancel(_ ticket: Ticket) {
        guard let job = jobs[ticket.key], job.handlers.removeValue(forKey: ticket.id) != nil,
              job.handlers.isEmpty else { return }
        drop(ticket.key, job)
    }

    /// これまでの先読みをやめて、files を順に先読みする
    public func preload(_ files: [ImageFile]) {
        let wanted = Set(files.map(\.key))
        for (key, job) in jobs where job.handlers.isEmpty && !wanted.contains(key) { drop(key, job) }
        for file in files where jobs[file.key] == nil && cached(file) == nil { _ = start(file, priority: .low) }
    }

    public func forgetAll() { memory.removeAllObjects() }

    private func drop(_ key: String, _ job: Job) {
        // 実行中のものは終わりまで進め、結果を活かす
        guard !job.operation.isExecuting else { return }
        job.operation.cancel()
        jobs[key] = nil
    }

    private func start(_ file: ImageFile, priority: Operation.QueuePriority, isSaved: Bool = false) -> Job {
        let job = Job()
        job.operation.queuePriority = priority
        job.operation.qualityOfService = priority == .veryHigh ? .userInitiated : preloadQoS
        job.operation.addExecutionBlock { [weak self, weak job] in
            guard let self, let job, !job.operation.isCancelled else { return }
            let value = autoreleasepool { self.work(file) }
            if let value { self.memory.setObject(value, forKey: file.key as NSString, cost: self.cost(value)) }
            DispatchQueue.main.async {
                // 取り消しと入れ違いになっても、待っている依頼には必ず返す
                if self.jobs[file.key] === job { self.jobs[file.key] = nil }
                let handlers = job.handlers.values
                job.handlers = [:]
                handlers.forEach { $0(value) }
            }
        }
        jobs[file.key] = job
        (file.isRemote && !isSaved ? remote : local).addOperation(job.operation)
        return job
    }
}
