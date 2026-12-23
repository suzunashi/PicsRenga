import AppKit
import ViewerCore

/// 一覧からのドラッグ。このアプリの中だけで受け取れる。
enum FileDrag {
    static let type = NSPasteboard.PasteboardType("local.mac-image-viewer.files")
    static var files: [ImageFile] = [] { didSet { checked = nil } }
    private static var checked: (path: String, isAccepted: Bool)?

    /// いまドラッグしているものを、このフォルダへ移動できるか。もともとそこにあるものだけなら受け取らない。
    static func accepts(_ folder: URL) -> Bool {
        if files.isEmpty || folder.path == "/" { return false }
        if let checked, checked.path == folder.path { return checked.isAccepted }
        let real = folder.resolvingSymlinksInPath().path
        let result = files.contains { ($0.flagPath as NSString).deletingLastPathComponent != real }
        checked = (folder.path, result)
        return result
    }
}

/// ファイルの移動とその取り消し、削除。1件ずつ順に裏で進め、様子を小さな表示で知らせる。
final class FileMoves: NSObject {
    enum Kind {
        case move, undo, redo
        var verb: String { self == .undo ? "元に戻" : "移動" }
    }

    /// 移動の途中経過。裏のスレッドと画面の両方から触る。
    private final class Progress {
        private let lock = NSLock()
        private var bytes: Int64 = 0, files = 0, isStopped = false
        func add(_ n: Int64) { lock.withLock { bytes += n } }
        func finishFile() { lock.withLock { files += 1 } }
        func stop() { lock.withLock { isStopped = true } }
        var isCancelled: Bool { lock.withLock { isStopped } }
        var state: (bytes: Int64, files: Int) { lock.withLock { (bytes, files) } }
    }

    let hud = NSVisualEffectView()
    weak var window: NSWindow?
    /// 移動できた分を渡す
    var onFinish: (([FileMove]) -> Void)?
    /// 削除を始める前と、終わったあと。渡すのはファイルの本当の場所(flagPath)。
    var onWillDelete: ((Set<String>) -> Void)?
    var onDelete: ((_ deleted: Set<String>) -> Void)?
    /// 計測では、本物のゴミ箱の代わりを使えるようにする
    var trash: (URL) throws -> Void = FileTrash.systemTrash
    /// すべて終わったときに1回だけ呼ぶ(アプリの終了を待たせるときに使う)
    var onIdle: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let button = NSButton(title: "", target: nil, action: nil)
    private let queue = DispatchQueue(label: "file-moves", qos: .userInitiated)
    private var waiting: [() -> Void] = []
    private(set) var isBusy = false
    private var progress: Progress?
    private var timer: Timer?
    private var hudID = 0
    private var undoStack: [[FileMove]] = []
    private var redoStack: [[FileMove]] = []

    override init() {
        super.init()
        hud.material = .hudWindow
        hud.blendingMode = .withinWindow
        hud.state = .active
        hud.wantsLayer = true
        hud.layer?.cornerRadius = 10
        hud.isHidden = true
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.isIndeterminate = false
        bar.controlSize = .small
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.refusesFirstResponder = true
        button.target = self
        let stack = NSStackView(views: [label, bar, button])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        hud.addSubview(stack)
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalToConstant: 120),
            stack.topAnchor.constraint(equalTo: hud.topAnchor), stack.bottomAnchor.constraint(equalTo: hud.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: hud.leadingAnchor), stack.trailingAnchor.constraint(equalTo: hud.trailingAnchor),
        ])
    }

    var canUndo: Bool { !isBusy && !undoStack.isEmpty }
    var canRedo: Bool { !isBusy && !redoStack.isEmpty }
    /// 計測用
    var hudText: String { hud.isHidden ? "" : label.stringValue }

    func move(_ files: [ImageFile], into folder: URL) {
        let real = folder.resolvingSymlinksInPath().path
        let moves = files.filter { ($0.flagPath as NSString).deletingLastPathComponent != real }
            .map { FileMove(from: $0.url, to: folder.appendingPathComponent($0.name)) }
        guard !moves.isEmpty else { return }
        waiting.append { [weak self] in self?.start(moves, .move) }
        next()
    }

    @objc func undo() {
        guard canUndo, let moves = undoStack.popLast() else { return }
        start(moves.reversed().map(\.reversed), .undo)
    }

    @objc func redo() {
        guard canRedo, let moves = redoStack.popLast() else { return }
        start(moves.reversed().map(\.reversed), .redo)
    }

    /// 写している途中のファイルはやめて片づける。すでに移したファイルはそのまま。
    @objc func stop() {
        waiting = []
        progress?.stop()
    }

    private func next() {
        guard !isBusy else { return }
        if waiting.isEmpty {
            onIdle?()
            onIdle = nil
        } else {
            waiting.removeFirst()()
        }
    }

    // MARK: 進め方

    private func start(_ moves: [FileMove], _ kind: Kind) {
        isBusy = true
        let progress = Progress()
        self.progress = progress
        // NASでは確認にも時間がかかるので、裏で調べる
        queue.async {
            let (ready, conflicts) = FileMover.split(moves)
            DispatchQueue.main.async {
                if conflicts.isEmpty {
                    self.run(ready, skipped: [], kind, progress)
                    return
                }
                self.ask(conflicts, others: ready.count) { answer in
                    switch answer {
                    case .alertFirstButtonReturn:
                        self.queue.async {
                            let all = ready + FileMover.renamed(conflicts, avoiding: ready)
                            DispatchQueue.main.async { self.run(all, skipped: [], kind, progress) }
                        }
                    case .alertSecondButtonReturn: self.run(ready, skipped: conflicts, kind, progress)
                    default: self.finish([], failed: [], left: moves, kind)
                    }
                }
            }
        }
    }

    private func ask(_ conflicts: [FileMove], others: Int, _ answer: @escaping (NSApplication.ModalResponse) -> Void) {
        let alert = NSAlert()
        let folder = conflicts[0].to.deletingLastPathComponent().lastPathComponent
        alert.messageText = conflicts.count == 1
            ? "「\(folder)」には、同じ名前の「\(conflicts[0].to.lastPathComponent)」があります"
            : "「\(folder)」には、同じ名前のファイルが\(conflicts.count)個あります"
        let example = FileMover.renamed([conflicts[0]], avoiding: [])[0].to.lastPathComponent
        alert.informativeText = (conflicts.count == 1 ? "" : Self.list(conflicts.map { $0.to.lastPathComponent }) + "\n\n")
            + "すでにあるファイルは上書きしません。名前を変えると「\(example)」のようになります。"
        alert.addButton(withTitle: "名前を変えて移動")
        alert.addButton(withTitle: others > 0 ? "同じ名前のものは移動しない" : "移動しない")
        if others > 0 { alert.addButton(withTitle: "すべてやめる") }
        // Escでもやめられるようにする
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        show(alert, answer)
    }

    private func show(_ alert: NSAlert, on other: NSWindow? = nil, _ answer: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = other?.isVisible == true ? other : window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: answer)
        } else {
            answer(alert.runModal())
        }
    }

    private static func list(_ names: [String]) -> String {
        names.prefix(5).joined(separator: "\n") + (names.count > 5 ? "\nほか\(names.count - 5)個" : "")
    }

    private func run(_ moves: [FileMove], skipped: [FileMove], _ kind: Kind, _ progress: Progress) {
        guard !moves.isEmpty else { finish([], failed: [], left: skipped, kind); return }
        showProgress(moves.count, kind.verb, progress)
        queue.async {
            var done: [FileMove] = [], left = skipped
            var failed: [(FileMove, String)] = []
            // 別のディスクへは「写す」と「確かめる」で2回読む
            let total = moves.reduce(Int64(0)) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.from.path)[.size] as? Int64) ?? 0) * 2 }
            DispatchQueue.main.async { self.bar.maxValue = Double(max(total, 1)) }
            for move in moves {
                if progress.isCancelled { left.append(move); continue }
                do {
                    try FileMover.move(move, isCancelled: { progress.isCancelled }, progress: progress.add)
                    done.append(move)
                    let from = FileMover.realPath(move.from), to = FileMover.realPath(move.to)
                    DispatchQueue.main.async { Flags.store.relocate(from: from, to: to) }
                } catch FileMover.Failure.cancelled {
                    left.append(move)
                } catch {
                    left.append(move)
                    failed.append((move, (error as? FileMover.Failure)?.message ?? error.localizedDescription))
                }
                progress.finishFile()
            }
            DispatchQueue.main.async { self.finish(done, failed: failed, left: left, kind) }
        }
    }

    private func finish(_ done: [FileMove], failed: [(FileMove, String)], left: [FileMove], _ kind: Kind) {
        timer?.invalidate()
        timer = nil
        progress = nil
        // 取り消しややり直しで動かせなかった分は、もう一度試せるように残す
        let rest = left.reversed().map(\.reversed)
        switch kind {
        case .move:
            if !done.isEmpty { undoStack.append(done); redoStack = [] }
        case .undo:
            if !rest.isEmpty { undoStack.append(rest) }
            if !done.isEmpty { redoStack.append(done) }
        case .redo:
            if !rest.isEmpty { redoStack.append(rest) }
            if !done.isEmpty { undoStack.append(done) }
        }
        isBusy = false
        if done.isEmpty { hud.isHidden = true } else { showResult(done, kind); onFinish?(done) }
        if !failed.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(failed.count)個のファイルを" + (kind == .undo ? "元に戻せませんでした" : "移動できませんでした")
            alert.informativeText = Self.list(failed.map { "\($0.0.from.lastPathComponent):\($0.1)" }) + "\n\n元のファイルは、元の場所に残っています。"
            show(alert) { _ in }
        }
        next()
    }

    // MARK: 削除

    /// 確かめてから削除する。確認は、操作したウィンドウに出す。
    func delete(_ files: [ImageFile], in window: NSWindow?) {
        guard !files.isEmpty, window?.attachedSheet == nil else { return }
        let remote = files.filter(\.isRemote).count
        let alert = NSAlert()
        alert.messageText = Self.what(files.map(\.name)) + "削除しますか?"
        let fate = remote == 0 ? "ゴミ箱に入れます。ゴミ箱を空にするまでは、取り出せます。"
            : remote == files.count ? "NASなどネットワーク上の場所にあるので、ゴミ箱が使えなければ完全に消えます。元に戻せません。"
            : "このうち\(remote)個はNASなどネットワーク上の場所にあるので、ゴミ箱が使えなければ完全に消えます。元に戻せません。\n残りはゴミ箱に入れます。"
        confirm(alert, files, fate, button: remote == 0 ? "ゴミ箱に入れる" : "削除", isPermanent: remote > 0, window) { [weak self] in
            self?.enqueueDelete(files, force: false, window)
        }
    }

    private func confirm(_ alert: NSAlert, _ files: [ImageFile], _ fate: String, button: String, isPermanent: Bool,
                         _ window: NSWindow?, _ action: @escaping () -> Void) {
        alert.informativeText = (files.count == 1 ? "" : Self.list(files.map(\.name)) + "\n\n") + fate
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "キャンセル")
        alert.buttons[1].keyEquivalent = "\u{1b}"
        if isPermanent {
            alert.alertStyle = .critical
            // 元に戻せないので、Returnだけでは消さない
            alert.buttons[0].keyEquivalent = ""
            alert.buttons[0].hasDestructiveAction = true
        }
        show(alert, on: window) { if $0 == .alertFirstButtonReturn { action() } }
    }

    private static func what(_ names: [String]) -> String {
        names.count == 1 ? "「\(names[0])」を" : "\(names.count)個のファイルを"
    }

    private func enqueueDelete(_ files: [ImageFile], force: Bool, _ window: NSWindow?) {
        waiting.append { [weak self, weak window] in self?.startDelete(files, force: force, window) }
        next()
    }

    private func startDelete(_ files: [ImageFile], force: Bool, _ window: NSWindow?) {
        isBusy = true
        let progress = Progress()
        self.progress = progress
        onWillDelete?(Set(files.map(\.flagPath)))
        showProgress(files.count, "削除", progress)
        let trash = trash
        queue.async {
            var trashed: [ImageFile] = [], erased: [ImageFile] = [], refused: [ImageFile] = []
            var failed: [(ImageFile, String)] = []
            for file in files {
                if progress.isCancelled { break }
                do {
                    if try FileTrash.discard(file, permanently: force || file.isRemote, trash: trash) { trashed.append(file) } else { erased.append(file) }
                } catch FileTrash.Failure.noTrash {
                    refused.append(file)
                } catch {
                    failed.append((file, (error as? FileTrash.Failure)?.message ?? error.localizedDescription))
                }
                progress.finishFile()
            }
            DispatchQueue.main.async { self.finishDelete(trashed, erased, refused, failed, window) }
        }
    }

    private func finishDelete(_ trashed: [ImageFile], _ erased: [ImageFile], _ refused: [ImageFile],
                              _ failed: [(ImageFile, String)], _ window: NSWindow?) {
        timer?.invalidate()
        timer = nil
        progress = nil
        isBusy = false
        let done = trashed + erased
        if done.isEmpty {
            hud.isHidden = true
        } else {
            Flags.store.clear(paths: done.map(\.flagPath))
            let what = Self.what(done.map(\.name))
            showResult(erased.isEmpty ? "\(what)ゴミ箱に入れました" : trashed.isEmpty ? "\(what)完全に削除しました"
                : "\(what)削除しました(ゴミ箱 \(trashed.count)個、完全に削除 \(erased.count)個)", hasButton: false)
        }
        // 開いていたウィンドウが閉じることがあるので、続きの確認より先に知らせる
        onDelete?(Set(done.map(\.flagPath)))
        func askAgain() {
            guard !refused.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = Self.what(refused.map(\.name)) + "完全に削除しますか?"
            confirm(alert, refused, "ゴミ箱が使えない場所にあるので、まだ削除していません。ここで削除すると完全に消え、元に戻せません。",
                    button: "完全に削除", isPermanent: true, window) { [weak self] in
                self?.enqueueDelete(refused, force: true, window)
            }
        }
        if failed.isEmpty {
            askAgain()
        } else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(failed.count)個のファイルを削除できませんでした"
            alert.informativeText = Self.list(failed.map { "\($0.0.name):\($0.1)" })
            show(alert, on: window) { _ in askAgain() }
        }
        next()
    }

    // MARK: 様子の表示

    private func showProgress(_ count: Int, _ verb: String, _ progress: Progress) {
        hudID += 1
        let start = Date()
        bar.doubleValue = 0
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            // すぐ終わるときは、ちらつかせない
            guard let self, Date().timeIntervalSince(start) > 0.4 else { return }
            let state = progress.state
            self.label.stringValue = progress.isCancelled ? "やめています…"
                : "\(verb)しています… \(min(state.files + 1, count)) / \(count)"
            self.bar.doubleValue = Double(state.bytes)
            self.bar.isHidden = state.bytes == 0
            self.button.title = "やめる"
            self.button.action = #selector(self.stop)
            self.button.isHidden = false
            self.hud.isHidden = false
        }
    }

    private func showResult(_ done: [FileMove], _ kind: Kind) {
        let folders = Set(done.map { $0.to.deletingLastPathComponent().path })
        let folder = folders.count == 1 ? "「\((folders.first! as NSString).lastPathComponent)」へ" : ""
        let what = done.count == 1 ? "「\(done[0].to.lastPathComponent)」を" : "\(done.count)個のファイルを"
        let text = kind == .undo ? "\(what)元に戻しました" : "\(what)\(folder)移動しました"
        button.title = "元に戻す"
        button.action = #selector(undo)
        showResult(text, hasButton: kind != .undo)
    }

    private func showResult(_ text: String, hasButton: Bool) {
        hudID += 1
        let id = hudID
        label.stringValue = text
        bar.isHidden = true
        button.isHidden = !hasButton
        hud.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.hudID == id else { return }
            self.hud.isHidden = true
        }
    }
}
