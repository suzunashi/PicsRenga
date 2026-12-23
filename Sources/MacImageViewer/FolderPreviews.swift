import AppKit
import ViewerCore

/// フォルダの中の最初の4枚を調べる。前に調べた結果があればすぐ渡し、変わっていないかを裏で確かめる。
/// メインスレッドから使う。
final class FolderPreviews {
    static let shared = FolderPreviews()
    static let count = 4

    final class Ticket {
        fileprivate let folder: String
        fileprivate init(_ folder: String) { self.folder = folder }
    }

    private final class Job {
        let read = BlockOperation(), check = BlockOperation()
        var handlers: [(ticket: Ticket, handler: ([ImageFile], Bool) -> Void)] = []
        /// read が書き、その終わりを待つ check が読む
        var old: FolderPreview?

        /// 順番待ちなら取りやめる。始まっていれば最後まで進め、結果を活かす。
        func cancelIfWaiting() -> Bool {
            guard !check.isExecuting else { return false }
            read.cancel()
            check.cancel()
            return true
        }
    }

    /// 保存した結果の読み出し。NASの応答待ちに巻き込まれないよう、確認とは分ける。
    private let disk = FolderPreviews.queue(4)
    private let network = FolderPreviews.queue(8)
    private var known: [String: FolderPreview] = [:]
    private var checked: Set<String> = []
    private var jobs: [String: Job] = [:]
    private var generation = 0

    private static func queue(_ threads: Int) -> OperationQueue {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = threads
        q.qualityOfService = .userInitiated
        return q
    }

    /// handler には、中のファイルと、前に見せたことのあるもの(縮小画像が保存済みのはず)かを渡す。
    /// 中身が変わっていたときは、もう一度呼ぶ。
    func request(_ folder: URL, handler: @escaping ([ImageFile], Bool) -> Void) -> Ticket {
        let path = folder.path, ticket = Ticket(path)
        if let preview = known[path] {
            handler(preview.files, true)
            if checked.contains(path) { return ticket }
        }
        if let job = jobs[path] {
            job.handlers.append((ticket, handler))
        } else {
            let job = Job()
            job.handlers = [(ticket, handler)]
            jobs[path] = job
            start(job, folder, known[path])
        }
        return ticket
    }

    func cancel(_ ticket: Ticket) {
        guard let job = jobs[ticket.folder] else { return }
        job.handlers.removeAll { $0.ticket === ticket }
        if job.handlers.isEmpty && job.cancelIfWaiting() { jobs[ticket.folder] = nil }
    }

    private func start(_ job: Job, _ folder: URL, _ remembered: FolderPreview?) {
        let id = generation, key = FolderPreview.cacheKey(folder)
        job.old = remembered
        job.read.addExecutionBlock { [unowned job] in
            if job.old == nil, let data = Library.store.readData(key),
               let saved = try? JSONDecoder().decode(FolderPreview.self, from: data) {
                job.old = saved
                DispatchQueue.main.async { [job] in
                    if id == self.generation { self.deliver(saved, folder, job, isSaved: true) }
                }
            }
            // まだ何も出せていないフォルダを、確認だけのものより先に調べる
            job.check.queuePriority = job.old == nil ? .normal : .low
        }
        // ここから先はNASを待つことがある
        job.check.addDependency(job.read)
        job.check.addExecutionBlock { [unowned job] in
            guard !job.check.isCancelled else { return }
            let old = job.old
            let isSame = old?.isCurrent(folder) == true
            let new = isSame ? old : try? FolderPreview(scanning: folder, count: Self.count)
            if !isSame, let new, let data = try? JSONEncoder().encode(new) { Library.store.writeData(key, data) }
            DispatchQueue.main.async { [job] in
                if self.jobs[folder.path] === job { self.jobs[folder.path] = nil }
                guard id == self.generation else { return }
                self.checked.insert(folder.path)
                guard let new else {
                    // 読めなかった。前の結果があれば、それを出したままにする
                    if old == nil { job.handlers.forEach { $0.handler([], false) } }
                    return
                }
                if let old, old.showsSame(new) { self.known[folder.path] = new } else { self.deliver(new, folder, job, isSaved: false) }
            }
        }
        disk.addOperation(job.read)
        network.addOperation(job.check)
    }

    private func deliver(_ preview: FolderPreview, _ folder: URL, _ job: Job, isSaved: Bool) {
        known[folder.path] = preview
        job.handlers.forEach { $0.handler(preview.files, isSaved) }
    }

    /// 一覧を開き直したときに呼ぶ。覚えているものはすぐ出しつつ、変わっていないかを確かめ直す。
    func recheckAll() {
        generation += 1
        checked = []
        jobs.values.forEach { _ = $0.cancelIfWaiting() }
        jobs = [:]
    }

    /// 計測用:確認まで終わったか
    var isIdle: Bool { jobs.isEmpty }
}
