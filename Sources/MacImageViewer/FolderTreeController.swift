import AppKit
import ViewerCore

final class FolderNode {
    let url: URL?
    let title: String
    weak var parent: FolderNode?
    /// nil はまだ読み込んでいない状態
    var children: [FolderNode]?
    var waiting: [() -> Void] = []
    var isLoading = false

    init(url: URL?, title: String, parent: FolderNode? = nil, children: [FolderNode]? = nil) {
        self.url = url
        self.title = title
        self.parent = parent
        self.children = children
        children?.forEach { $0.parent = self }
    }
}

/// 左側のフォルダツリー。中身は開いたときに裏で読み込む。
final class FolderTreeController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    var onSelect: ((URL) -> Void)?
    /// ファイルをフォルダの上に落としたとき
    var onDrop: ((URL, [ImageFile]) -> Void)?
    let favorites = Accordion(heading: "お気に入りフォルダ", hint: "フォルダを右クリックして登録", maxHeight: 180)
    let flags = Accordion(heading: "フラグ", hint: "", maxHeight: 224)
    let history = Accordion(heading: "最近開いたフォルダ", hint: "まだありません", maxHeight: 180)
    /// 右クリックで、お気に入りの登録・解除を選んだとき
    var onToggleFavorite: ((URL) -> Void)?
    private let outline = NSOutlineView()
    private let places = FolderNode(url: nil, title: "場所", children: [])
    private var sections: [FolderNode] { [places] }
    private var isRevealing = false
    private var revealID = 0
    /// NASなどがツリーに現れるのを待っているフォルダ
    private var pendingReveal: URL?

    override func loadView() {
        let column = NSTableColumn(identifier: .init("folder"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.floatsGroupRows = false
        outline.dataSource = self
        outline.delegate = self
        outline.registerForDraggedTypes([FileDrag.type])
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let root = NSView()
        let lists = NSStackView(views: [favorites, flags, history].map { addChild($0); return $0.view })
        lists.orientation = .vertical
        lists.spacing = 6
        for v in [lists, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        for v in lists.views { v.widthAnchor.constraint(equalTo: lists.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: lists.topAnchor, constant: -6),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            lists.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            lists.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            lists.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
        ])
        view = root
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(self, selector: #selector(reloadPlaces), name: name, object: nil)
        }
        reloadPlaces()
    }

    @objc private func reloadPlaces() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var known: [String: FolderNode] = [:]
        for node in places.children! { known[node.url!.path] = node }
        func node(_ url: URL, _ title: String) -> FolderNode {
            known[url.path] ?? FolderNode(url: url, title: title, parent: places)
        }
        if known.isEmpty {
            places.children = [node(home, "ホーム"), node(URL(fileURLWithPath: "/"), "このMac")]
            reloadAll()
        }
        // 応答しないNASがあっても固まらないよう、裏で調べる
        DispatchQueue.global(qos: .userInitiated).async {
            let volumes = (FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
                .filter { $0.path != "/" }
            DispatchQueue.main.async {
                let fixed = Array(self.places.children!.prefix(2))
                self.places.children = fixed + volumes.map { node($0, $0.lastPathComponent) }
                self.reloadAll()
                if let url = self.pendingReveal { self.reveal(url) }
            }
        }
    }

    private func reloadAll() {
        let selected = outline.selectedRow >= 0 ? outline.item(atRow: outline.selectedRow) : nil
        isRevealing = true
        outline.reloadData()
        sections.forEach { outline.expandItem($0) }
        if let selected {
            let row = outline.row(forItem: selected)
            if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }
        }
        isRevealing = false
    }

    private func load(_ node: FolderNode, then: @escaping () -> Void) {
        guard let url = node.url, node.children == nil else { then(); return }
        node.waiting.append(then)
        guard !node.isLoading else { return }
        node.isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let folders = try? FolderScanner.subfolders(of: url)
            DispatchQueue.main.async {
                node.isLoading = false
                // 読めなかったときは未読み込みのままにし、開き直せば再試行する
                node.children = folders?.map { FolderNode(url: $0, title: $0.lastPathComponent, parent: node) }
                self.outline.reloadItem(node, reloadChildren: true)
                if folders == nil { self.outline.collapseItem(node) }
                let waiting = node.waiting
                node.waiting = []
                waiting.forEach { $0() }
            }
        }
    }

    /// 計測用
    var treeHeight: CGFloat { outline.enclosingScrollView?.frame.height ?? 0 }
    var selectedPath: String? { (outline.item(atRow: outline.selectedRow) as? FolderNode)?.url?.path }

    /// ツリーを開いて、そのフォルダを選んだ状態にする
    func reveal(_ url: URL) {
        revealID += 1
        pendingReveal = nil
        let id = revealID
        let path = url.standardizedFileURL.path
        if let current = outline.item(atRow: outline.selectedRow) as? FolderNode, current.url?.path == path { return }
        func contains(_ node: FolderNode) -> Bool {
            guard let base = node.url?.path else { return false }
            return path == base || path.hasPrefix(base == "/" ? "/" : base + "/")
        }
        func descend(_ node: FolderNode) {
            guard id == revealID else { return }
            if node.url?.path == path { select(node); return }
            let wasLoaded = node.children != nil
            load(node) {
                guard id == self.revealID else { return }
                guard let next = node.children?.first(where: contains) else {
                    // 前に読み込んだあとでできたフォルダかもしれないので、一度だけ読み直す
                    if wasLoaded { node.children = nil; descend(node) }
                    return
                }
                self.outline.expandItem(node)
                descend(next)
            }
        }
        // 外付けやNASは「このMac」の下には出ないので、それぞれの項目からたどる
        let isVolume = path.hasPrefix("/Volumes/")
        let roots = places.children!.filter { contains($0) && !(isVolume && $0.url?.path == "/") }
        if roots.isEmpty { pendingReveal = url }
        if let root = roots.max(by: { $0.url!.path.count < $1.url!.path.count }) { descend(root) }
    }

    private func select(_ node: FolderNode) {
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        isRevealing = true
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        isRevealing = false
    }

    // MARK: 表示

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? FolderNode else { return sections.count }
        return node.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? FolderNode)?.children?[index] ?? sections[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as! FolderNode).children?.isEmpty != true
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { (item as! FolderNode).url == nil }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as! FolderNode).url != nil }
    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool { (item as! FolderNode).url != nil }

    func outlineViewItemWillExpand(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? FolderNode { load(node) {} }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let node = item as! FolderNode
        let id = NSUserInterfaceItemIdentifier(node.url == nil ? "header" : "cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let cell = NSTableCellView()
            cell.identifier = id
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text
            var left = cell.leadingAnchor
            if node.url != nil {
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.imageView = image
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 18),
                ])
                left = image.trailingAnchor
            }
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: left, constant: 5),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }()
        cell.textField?.stringValue = node.title
        cell.toolTip = node.url?.path
        var symbol = "folder"
        if node.parent === places {
            symbol = node.title == "ホーム" ? "house" : (node.url?.path == "/" ? "desktopcomputer" : "externaldrive")
        }
        cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isRevealing, let url = (outline.item(atRow: outline.selectedRow) as? FolderNode)?.url else { return }
        revealID += 1
        pendingReveal = nil
        onSelect?(url)
    }

    // MARK: ドラッグでの移動

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        // 行の間ではなく、カーソルの下のフォルダに落とす
        let row = outline.row(at: outline.convert(info.draggingLocation, from: nil))
        guard let node = outline.item(atRow: row) as? FolderNode, let url = node.url, FileDrag.accepts(url) else { return [] }
        outline.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .move
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let url = (item as? FolderNode)?.url, FileDrag.accepts(url) else { return false }
        onDrop?(url, FileDrag.files)
        return true
    }

    /// 計測用:そのフォルダの行の中心(ウィンドウ内の座標)
    func rowCenter(_ title: String) -> CGPoint? {
        (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? FolderNode)?.title == title }.map {
            let r = outline.rect(ofRow: $0)
            return outline.convert(CGPoint(x: r.midX, y: r.midY), to: nil)
        }
    }
    func expandSelected() { outline.expandItem(outline.item(atRow: outline.selectedRow)) }
    var dropTarget: NSOutlineView { outline }

    // MARK: 右クリック

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let node = outline.item(atRow: outline.clickedRow) as? FolderNode, let url = node.url else { return }
        let registered = Settings.favorites.contains { $0.path == url.path }
        let item = NSMenuItem(title: registered ? "お気に入りから外す" : "お気に入りに登録",
                              action: #selector(toggleFavorite(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = url
        menu.addItem(item)
        let refresh = NSMenuItem(title: "フォルダの一覧を更新", action: #selector(refreshNode(_:)), keyEquivalent: "")
        refresh.target = self
        refresh.representedObject = node
        menu.addItem(refresh)
    }

    @objc private func toggleFavorite(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { onToggleFavorite?(url) }
    }

    /// フラグの一覧を見ている間は、ツリーの選択を外す
    func clearSelection() {
        revealID += 1
        pendingReveal = nil
        isRevealing = true
        outline.deselectAll(nil)
        isRevealing = false
    }

    @objc private func refreshNode(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? FolderNode, !node.isLoading else { return }
        node.children = nil
        load(node) { self.outline.expandItem(node) }
    }
}
