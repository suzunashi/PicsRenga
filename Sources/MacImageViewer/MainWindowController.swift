import AppKit
import ViewerCore

/// 一覧に出しているもの
enum Place: Equatable {
    case folder(URL)
    case flag(Int)

    static func == (a: Place, b: Place) -> Bool {
        switch (a, b) {
        case (.folder(let x), .folder(let y)): return x.path == y.path
        case (.flag(let x), .flag(let y)): return x == y
        default: return false
        }
    }
}

/// サムネイルリストウィンドウ。フォルダの中身を、タイル表示かレンガ表示で並べる
final class MainWindowController: NSWindowController, NSMenuItemValidation, NSToolbarDelegate, NSToolbarItemValidation {
    let tree = FolderTreeController()
    let grid = GridController()
    private let countLabel = NSTextField(labelWithString: "")
    private let sortButton = NSPopUpButton()
    private let slider = NSSlider(value: Settings.thumbnailSize, minValue: 120, maxValue: 400, target: nil, action: nil)
    private var viewers: [ViewerWindowController] = []
    private let modeSwitch = NSSegmentedControl()
    let moves = FileMoves()
    /// ファイルを移動したあとは、並びが同じでもフォルダのタイルまで描き直す
    private var needsRedraw = false
    private var starItem: NSToolbarItem?
    private(set) var place: Place?
    var folder: URL? { if case .folder(let url) = place { return url } else { return nil } }
    private var backStack: [Place] = []
    private var forwardStack: [Place] = []
    private var generation = 0
    private var failed = false
    private var watcher: DispatchSourceFileSystemObject?
    private var pendingReload: DispatchWorkItem?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "PicsRenga"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let split = NSSplitViewController()
        let side = NSSplitViewItem(sidebarWithViewController: tree)
        side.minimumThickness = 180
        side.maximumThickness = 480
        side.canCollapse = false
        split.addSplitViewItem(side)
        let right = NSViewController()
        right.view = makeContent()
        right.addChild(grid)
        split.addSplitViewItem(NSSplitViewItem(viewController: right))
        split.splitView.autosaveName = "split"
        window.contentViewController = split
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.contentMinSize = NSSize(width: 640, height: 400)
        window.center()
        window.setFrameAutosaveName("main")

        tree.onSelect = { [weak self] in self?.navigate(to: .folder($0)) }
        tree.onToggleFavorite = { [weak self] in self?.toggleFavorite(url: $0) }
        moves.window = window
        moves.onFinish = { [weak self] in self?.filesMoved($0) }
        moves.onWillDelete = { [weak self] paths in self?.viewers.forEach { $0.willDelete(paths) } }
        moves.onDelete = { [weak self] in self?.filesDeleted($0) }
        grid.onDelete = { [weak self] in self?.deleteFiles(nil) }
        grid.onDrop = { [weak self] in self?.moves.move($1, into: $0) }
        tree.onDrop = { [weak self] in self?.moves.move($1, into: $0) }
        grid.onOpenFolder = { [weak self] in self?.go(to: $0) }
        grid.onOpen = { [weak self] in self?.openViewer(at: $0) }
        grid.folderMenu = { [weak self] url in
            let menu = NSMenu()
            menu.addItem(ActionItem("開く") { self?.go(to: url) })
            menu.addItem(ActionItem(Self.isFavorite(url) ? "お気に入りから外す" : "お気に入りに登録") { self?.toggleFavorite(url: url) })
            return menu
        }
        grid.fileMenuExtras = { [weak self] files in
            guard case .flag = self?.place, files.count == 1 else { return [] }
            return [ActionItem("入っているフォルダを開く") { self?.go(to: files[0].url.deletingLastPathComponent()) }]
        }
        showFavorites()
        showFlags()
        showHistory()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFlags), name: Flags.didChange, object: nil)
        Flags.store.reconcile()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(volumeMounted), name: NSWorkspace.didMountNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func makeContent() -> NSView {
        ImageOrder.allCases.forEach { sortButton.addItem(withTitle: $0.title) }
        sortButton.selectItem(at: ImageOrder.allCases.firstIndex(of: Settings.sortOrder)!)
        sortButton.target = self
        sortButton.action = #selector(sortChanged)
        slider.target = self
        slider.action = #selector(sizeChanged)
        slider.toolTip = "サムネイルの大きさ"
        slider.widthAnchor.constraint(equalToConstant: 180).isActive = true
        countLabel.textColor = .secondaryLabelColor
        countLabel.lineBreakMode = .byTruncatingMiddle
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        func icon(_ name: String) -> NSImageView {
            NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil)!)
        }
        modeSwitch.segmentCount = 2
        for (i, symbol, tip) in [(0, "square.grid.2x2", "タイル表示"), (1, "rectangle.3.group.fill", "レンガ表示")] {
            modeSwitch.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: tip), forSegment: i)
            modeSwitch.setToolTip(tip, forSegment: i)
        }
        modeSwitch.trackingMode = .selectOne
        modeSwitch.selectedSegment = Settings.isMosaic ? 1 : 0
        modeSwitch.target = self
        modeSwitch.action = #selector(modeChanged)
        modeSwitch.setAccessibilityLabel("表示のしかた")
        let bar = NSStackView(views: [countLabel, modeSwitch, sortButton, icon("photo"), slider, icon("photo.fill")])
        bar.spacing = 8
        bar.distribution = .fill
        sortButton.setContentHuggingPriority(.required, for: .horizontal)
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        let line = NSBox()
        line.boxType = .separator
        let root = NSView()
        for v in [grid.view, line, bar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
            v.leadingAnchor.constraint(equalTo: root.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: root.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            grid.view.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            grid.view.bottomAnchor.constraint(equalTo: line.topAnchor),
            line.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: 38),
        ])
        moves.hud.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(moves.hud)
        NSLayoutConstraint.activate([
            moves.hud.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            moves.hud.bottomAnchor.constraint(equalTo: line.topAnchor, constant: -14),
            moves.hud.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
        ])
        return root
    }

    func openInitialFolder() {
        let folder = Settings.lastFolder
            ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        go(to: folder)
    }

    /// フォルダを開き、ツリーもその場所まで開く
    func go(to url: URL) {
        navigate(to: .folder(url))
        tree.reveal(url)
    }

    func navigate(to next: Place) {
        if let place, place != next {
            backStack.append(place)
            forwardStack = []
        }
        open(next)
    }

    @objc func goBack(_ sender: Any?) {
        guard let next = backStack.popLast() else { return }
        if let place { forwardStack.append(place) }
        openAndReveal(next)
    }

    @objc func goForward(_ sender: Any?) {
        guard let next = forwardStack.popLast() else { return }
        if let place { backStack.append(place) }
        openAndReveal(next)
    }

    private func openAndReveal(_ next: Place) {
        open(next)
        if case .folder(let url) = next { tree.reveal(url) }
    }

    private func isEnabled(_ action: Selector?) -> Bool {
        switch action {
        case #selector(goBack(_:)): return !backStack.isEmpty
        case #selector(goForward(_:)): return !forwardStack.isEmpty
        case #selector(chooseFolder(_:)), #selector(toggleMosaic(_:)): return true
        case #selector(deleteFiles(_:)): return !grid.selectedFiles.isEmpty && window?.attachedSheet == nil
        case #selector(undoMove(_:)): return moves.canUndo && window?.attachedSheet == nil
        case #selector(redoMove(_:)): return moves.canRedo && window?.attachedSheet == nil
        case #selector(reloadFolder(_:)): return place != nil
        default: return folder != nil
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool { isEnabled(item.action) }

    private static let backID = NSToolbarItem.Identifier("back"), forwardID = NSToolbarItem.Identifier("forward"),
                       starID = NSToolbarItem.Identifier("favorite")
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.backID, Self.forwardID, .flexibleSpace, Self.starID]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.isBordered = true
        item.target = self
        if id == Self.starID {
            item.label = "お気に入り"
            item.action = #selector(toggleFavorite(_:))
            starItem = item
            updateStar()
            return item
        }
        let isBack = id == Self.backID
        item.label = isBack ? "戻る" : "進む"
        item.toolTip = isBack ? "直前に見ていた一覧に戻る" : "戻る前の一覧に進む"
        item.image = NSImage(systemSymbolName: isBack ? "chevron.left" : "chevron.right", accessibilityDescription: item.label)
        item.isNavigational = true
        item.action = isBack ? #selector(goBack(_:)) : #selector(goForward(_:))
        return item
    }

    // MARK: お気に入り・フラグ・履歴

    private static func isFavorite(_ url: URL) -> Bool { Settings.favorites.contains { $0.path == url.path } }

    func toggleFavorite(url: URL) {
        if Self.isFavorite(url) {
            Settings.favorites.removeAll { $0.path == url.path }
        } else {
            Settings.favorites.append(url)
        }
        showFavorites()
        updateStar()
    }

    @objc func toggleFavorite(_ sender: Any?) {
        if let folder { toggleFavorite(url: folder) }
    }

    private func updateStar() {
        let on = folder.map(Self.isFavorite) ?? false
        starItem?.toolTip = on ? "このフォルダをお気に入りから外す" : "このフォルダをお気に入りに登録"
        starItem?.image = NSImage(systemSymbolName: on ? "star.fill" : "star", accessibilityDescription: starItem?.toolTip)
    }

    private func item(for url: URL) -> Accordion.Item {
        // 同じ名前のフォルダを見分けられるよう、1つ上のフォルダ名も添える
        let parent = url.deletingLastPathComponent().lastPathComponent
        var item = Accordion.Item(title: url.lastPathComponent)
        item.detail = url.path == "/" || parent == "/" ? nil : parent
        item.toolTip = url.path
        item.onSelect = { [weak self] in
            self?.go(to: url)
            self?.grid.focus()
        }
        return item
    }

    private func showFavorites() {
        tree.favorites.show(Settings.favorites.map { url in
            var item = item(for: url)
            item.icon = NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .regular).applying(.init(paletteColors: [.systemYellow])))
            item.menu = [("お気に入りから外す", { [weak self] in self?.toggleFavorite(url: url) })]
            return item
        })
    }

    private func showHistory() {
        tree.history.show(Settings.history.map { url in
            var item = item(for: url)
            item.menu = [
                (Self.isFavorite(url) ? "お気に入りから外す" : "お気に入りに登録", { [weak self] in
                    self?.toggleFavorite(url: url)
                    self?.showHistory()
                }),
                ("履歴から外す", { [weak self] in
                    Settings.history.removeAll { $0.path == url.path }
                    self?.showHistory()
                }),
                ("履歴をすべて消す", { [weak self] in
                    Settings.history = []
                    self?.showHistory()
                }),
            ]
            return item
        })
    }

    private func showFlags() {
        let counts = Flags.store.counts
        tree.flags.show((0..<FlagStore.count).map { flag in
            var item = Accordion.Item(icon: Flags.icon(flag), title: Flags.store.label(flag))
            item.detail = counts[flag] == 0 ? nil : "\(counts[flag])"
            item.toolTip = "「\(item.title)」のフラグが付いたファイルを見る。右クリックで名前を変える"
            item.isActive = place == .flag(flag)
            item.onSelect = { [weak self] in
                self?.navigate(to: .flag(flag))
                self?.grid.focus()
            }
            item.menu = [("名前を変える…", { [weak self] in self?.renameFlag(flag) })]
            return item
        })
    }

    private func renameFlag(_ flag: Int) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "フラグの名前"
        alert.icon = Flags.icon(flag).withSymbolConfiguration(.init(pointSize: 40, weight: .regular))
        let field = NSTextField(string: Flags.store.label(flag))
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "変更")
        alert.addButton(withTitle: "やめる")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) {
            if $0 == .alertFirstButtonReturn { Flags.store.setLabel(flag, field.stringValue) }
        }
    }

    @objc private func refreshFlags() {
        showFlags()
        guard case .flag(let flag) = place else { return }
        window?.title = Flags.store.label(flag)
        open(.flag(flag), isReload: true)
    }

    // MARK: 開く

    func open(_ url: URL) { open(.folder(url)) }

    private typealias Found = (folders: [URL], files: [ImageFile], missing: Int)

    func open(_ next: Place, isReload: Bool = false) {
        generation += 1
        let id = generation
        let isReload = isReload && next == place && !failed
        let previous = place
        place = next
        failed = false
        switch next {
        case .folder(let url):
            Settings.lastFolder = url
            // NASに名前を問い合わせると、応答まで画面が止まる
            window?.title = url.path.hasPrefix("/Volumes/") ? url.lastPathComponent : FileManager.default.displayName(atPath: url.path)
            window?.subtitle = url.path
        case .flag(let flag):
            window?.title = Flags.store.label(flag)
            window?.subtitle = "フラグの付いたファイル"
            tree.clearSelection()
        }
        if previous != next { showFlags() }
        updateStar()
        window?.toolbar?.validateVisibleItems()
        if !isReload {
            stopWatching()
            countLabel.stringValue = ""
            grid.show(folders: [], files: [], message: nil, keepPosition: false)
            // すぐ終わるときは「読み込み中」をちらつかせない
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.showWaiting(id, "読み込んでいます…")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                self?.showWaiting(id, "フォルダからの応答を待っています。\nNASの場合は、電源や接続を確認してください。")
            }
        }
        let order = Settings.sortOrder
        var paths: [String] = []
        if case .flag(let flag) = next { paths = Flags.store.paths(with: flag) }
        DispatchQueue.global(qos: .userInitiated).async {
            var descriptor: Int32 = -1
            let result: Result<Found, Error>
            switch next {
            case .folder(let url):
                result = Result {
                    let found = try FolderScanner.contents(of: url)
                    return (found.folders, order.sort(found.images), 0)
                }
                if !isReload { descriptor = Darwin.open(url.path, O_EVTONLY) }
            case .flag:
                let files = paths.compactMap(FolderScanner.image(atPath:))
                result = .success(([], order.sort(files), paths.count - files.count))
            }
            DispatchQueue.main.async {
                guard id == self.generation else {
                    if descriptor >= 0 { Darwin.close(descriptor) }
                    return
                }
                self.finish(next, result, isReload: isReload)
                if descriptor >= 0 { self.watch(descriptor) }
            }
        }
        // 移動や改名のあったファイルを探し直す。見つかれば refreshFlags から読み直される。
        if !isReload, case .flag = next { Flags.store.reconcile() }
    }

    private var finished = 0

    private func showWaiting(_ id: Int, _ text: String) {
        guard id == generation, finished != id else { return }
        grid.show(folders: [], files: [], message: text, keepPosition: false)
    }

    private func finish(_ place: Place, _ result: Result<Found, Error>, isReload: Bool) {
        finished = generation
        switch result {
        case .success(let (folders, files, missing)):
            if !isReload, case .folder(let url) = place {
                Settings.history = [url] + Settings.history.filter { $0.path != url.path }
                showHistory()
            }
            if isReload && !needsRedraw && files == grid.files && folders == grid.folders { return }
            needsRedraw = false
            grid.show(folders: folders, files: files, message: emptyMessage(folders, files), keepPosition: isReload)
            let images = files.filter { !$0.isVideo }.count
            countLabel.stringValue = [folders.isEmpty ? nil : "フォルダ\(folders.count)個", images == 0 ? nil : "画像\(images)枚",
                                      files.count == images ? nil : "動画\(files.count - images)本",
                                      missing == 0 ? nil : "見つからないファイル\(missing)個"]
                .compactMap { $0 }.joined(separator: "・")
        case .failure(let error):
            failed = true
            countLabel.stringValue = ""
            let nsError = error as NSError
            let text: String
            if nsError.code == NSFileReadNoPermissionError {
                text = "このフォルダを見る許可がありません。\n「システム設定」→「プライバシーとセキュリティ」→「ファイルとフォルダ」で、PicsRengaを許可してください。"
            } else if folder?.path.hasPrefix("/Volumes/") == true {
                text = "NASまたは外付けディスクのフォルダを開けませんでした。\n接続を確認してから、もう一度フォルダを選んでください。"
            } else {
                text = "フォルダを開けませんでした。\n\(error.localizedDescription)"
            }
            grid.show(folders: [], files: [], message: text, keepPosition: false)
        }
    }

    private func emptyMessage(_ folders: [URL], _ files: [ImageFile]) -> String? {
        guard folders.isEmpty && files.isEmpty else { return nil }
        if case .flag(let flag) = place {
            return "「\(Flags.store.label(flag))」のフラグが付いたファイルはありません。\n画像を右クリックするか、選んで数字キー\((flag + 1) % 10)を押すと付けられます。"
        }
        return "このフォルダには画像も動画もフォルダもありません"
    }

    // MARK: フォルダの変化を反映

    private func watch(_ descriptor: Int32) {
        stopWatching()
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.pendingReload?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.reloadFolder(nil) }
            self.pendingReload = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
        source.setCancelHandler { Darwin.close(descriptor) }
        source.resume()
        watcher = source
    }

    private func stopWatching() {
        pendingReload?.cancel()
        watcher?.cancel()
        watcher = nil
    }

    @objc private func volumeMounted() {
        if failed, let folder { go(to: folder) }
        if case .flag = place { reloadFolder(nil) }
    }

    // MARK: ファイルの移動

    private func filesMoved(_ done: [FileMove]) {
        // 開いている一枚絵ウィンドウも、新しい場所を見るようにする
        let places = Dictionary(done.map { ($0.from.path, $0.to) }, uniquingKeysWith: { $1 })
        viewers.forEach { $0.filesMoved(places) }
        needsRedraw = true
        NotificationCenter.default.post(name: Flags.didChange, object: nil)
        reloadFolder(nil)
    }

    private func filesDeleted(_ paths: Set<String>) {
        viewers.forEach { $0.filesDeleted(paths) }
        guard !paths.isEmpty else { return }
        needsRedraw = true
        reloadFolder(nil)
    }

    @objc func deleteFiles(_ sender: Any?) { moves.delete(grid.selectedFiles, in: window) }
    @objc func undoMove(_ sender: Any?) { moves.undo() }
    @objc func redoMove(_ sender: Any?) { moves.redo() }

    // MARK: 操作

    func openViewer(at index: Int) {
        guard grid.files.indices.contains(index) else { return }
        let viewer = ViewerWindowController(files: grid.files, index: index, previous: viewers.last?.window)
        viewer.onDelete = { [weak self, weak viewer] in self?.moves.delete([$0], in: viewer?.window) }
        viewer.onClose = { [weak self, weak viewer] in self?.viewers.removeAll { $0 === viewer } }
        viewers.append(viewer)
        viewer.showWindow(nil)
    }

    var latestViewer: ViewerWindowController? { viewers.last }

    @objc private func sortChanged() {
        let order = ImageOrder.allCases[sortButton.indexOfSelectedItem]
        Settings.sortOrder = order
        grid.show(folders: grid.folders, files: order.sort(grid.files), message: emptyMessage(grid.folders, grid.files), keepPosition: false)
        grid.focus()
    }

    @objc private func sizeChanged() {
        Settings.thumbnailSize = slider.doubleValue.rounded()
        grid.applySize(Settings.thumbnailSize)
    }

    @objc func chooseFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        panel.prompt = "開く"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] in
            guard $0 == .OK, let url = panel.url else { return }
            self?.go(to: url)
        }
    }

    @objc func goToParent(_ sender: Any?) {
        if let folder, folder.path != "/" { go(to: folder.deletingLastPathComponent()) }
    }

    @objc private func modeChanged() { setMosaic(modeSwitch.selectedSegment == 1) }
    @objc func toggleMosaic(_ sender: Any?) { setMosaic(!grid.isMosaic) }

    private func setMosaic(_ on: Bool) {
        Settings.isMosaic = on
        modeSwitch.selectedSegment = on ? 1 : 0
        grid.setMosaic(on)
        grid.focus()
    }

    @objc func reloadFolder(_ sender: Any?) {
        guard let place else { return }
        // 「最新の状態に更新」では、フォルダのタイルも確かめ直す
        if sender != nil { needsRedraw = true }
        open(place, isReload: true)
        Flags.store.reconcile()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        isEnabled(item.action)
    }
}
