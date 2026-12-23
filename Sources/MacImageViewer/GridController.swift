import AppKit
import ViewerCore

private final class GridView: NSCollectionView {
    var onOpen: ((Int) -> Void)?
    var onFlag: ((Int) -> Void)?
    var onMenu: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        // 選んでいないものを右クリックしたら、それだけを選び直す
        if !selectionIndexPaths.contains(path) { selectionIndexPaths = [path] }
        return onMenu?(path.item)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2,
              let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return }
        onOpen?(path.item)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, let path = selectionIndexPaths.first {
            onOpen?(path.item)
        } else if let flag = Flags.flag(for: event) {
            onFlag?(flag)
        } else {
            super.keyDown(with: event)
        }
    }
}

final class ThumbnailItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("thumbnail")
    static let labelHeight: CGFloat = 24
    private let imageLayer = CALayer()
    private let label = NSTextField(labelWithString: "")
    private let broken = NSImageView()
    private let folderIcon = NSImageView()
    private var isFolder = false
    /// フォルダの中身を見せる2×2のタイルと、その台紙
    private let plate = CALayer()
    private let tiles = (0..<FolderPreviews.count).map { _ in CALayer() }
    private var tileTickets: [KeyedLoader<CGImage>.Ticket] = []
    private var previewTicket: FolderPreviews.Ticket?
    private var showsTiles = false
    private let badges = FlagBadges(overlay: true)
    private let selectionFrame = CALayer()
    /// 敷き詰め表示。画像は枠いっぱいに、フォルダは中の画像と名前を見せる。
    var isMosaic = false {
        didSet {
            guard isMosaic != oldValue else { return }
            view.layer?.cornerRadius = isMosaic ? 0 : 8
            imageLayer.contentsGravity = isMosaic ? .resizeAspectFill : .resizeAspect
            imageLayer.masksToBounds = isMosaic
            updateSelection()
            updateFlags()
            view.needsLayout = true
        }
    }
    private let playMark = PlayMark()
    private var ticket: KeyedLoader<CGImage>.Ticket?
    private(set) var file: ImageFile?
    /// 表示が決まったか(開けない画像の印も含む)
    var hasImage: Bool { isFolder || imageLayer.contents != nil || !broken.isHidden }

    private final class Root: NSView {
        var onLayout: (() -> Void)?
        override func layout() { super.layout(); onLayout?() }
        // 画像の上のクリックも一覧側で受け取る
        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    }

    override func loadView() {
        let root = Root()
        root.wantsLayer = true
        root.layer?.cornerRadius = 8
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.minificationFilter = .linear
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        root.layer?.addSublayer(imageLayer)
        plate.cornerRadius = 8
        plate.backgroundColor = NSColor.gray.withAlphaComponent(0.18).cgColor
        plate.isHidden = true
        for tile in tiles {
            tile.contentsGravity = .resizeAspectFill
            tile.minificationFilter = .trilinear
            tile.masksToBounds = true
            tile.cornerRadius = 4
            plate.addSublayer(tile)
        }
        root.layer?.addSublayer(plate)
        playMark.isHidden = true
        root.layer?.addSublayer(playMark)
        label.alignment = .center
        label.font = .systemFont(ofSize: 11)
        label.lineBreakMode = .byTruncatingMiddle
        broken.image = NSImage(systemSymbolName: "photo.badge.exclamationmark", accessibilityDescription: "開けない画像")
        broken.symbolConfiguration = .init(pointSize: 28, weight: .light)
        broken.contentTintColor = .tertiaryLabelColor
        broken.isHidden = true
        playMark.isHidden = true
        folderIcon.image = NSImage(named: NSImage.folderName)
        folderIcon.imageScaling = .scaleProportionallyUpOrDown
        folderIcon.isHidden = true
        root.addSubview(broken)
        root.addSubview(folderIcon)
        root.addSubview(label)
        root.addSubview(badges)
        selectionFrame.borderColor = NSColor.controlAccentColor.cgColor
        selectionFrame.borderWidth = 4
        selectionFrame.isHidden = true
        selectionFrame.zPosition = 1
        root.layer?.addSublayer(selectionFrame)
        root.onLayout = { [weak self, unowned root] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            self.selectionFrame.frame = root.bounds
            if self.isMosaic && self.isFolder {
                self.label.frame = CGRect(x: 6, y: 4, width: max(0, root.bounds.width - 12), height: 16)
                self.layoutFolder(CGRect(x: 0, y: Self.labelHeight, width: root.bounds.width, height: max(0, root.bounds.height - Self.labelHeight)))
                return
            }
            if self.isMosaic {
                self.imageLayer.frame = root.bounds
                self.broken.frame = root.bounds
                self.playMark.place(center: CGPoint(x: root.bounds.midX, y: root.bounds.midY), diameter: min(44, root.bounds.height * 0.25))
                return
            }
            let area = root.bounds.insetBy(dx: 6, dy: 6)
            self.label.frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: 16)
            let picture = CGRect(x: area.minX, y: area.minY + Self.labelHeight,
                                 width: area.width, height: max(0, area.height - Self.labelHeight))
            self.imageLayer.frame = picture
            self.broken.frame = picture
            self.playMark.place(center: CGPoint(x: picture.midX, y: picture.midY), diameter: picture.width * 0.2)
            self.layoutFolder(picture)
            self.badges.setFrameSize(self.badges.size(fitting: picture.width - 8))
            self.badges.setFrameOrigin(NSPoint(x: picture.minX + 4, y: picture.maxY - self.badges.frame.height - 4))
        }
        view = root
    }

    private func layoutFolder(_ picture: CGRect) {
        // 中の画像を見せるときは、フォルダだと分かるよう左下に小さな印を残す
        let badge = picture.width * 0.18
        folderIcon.frame = showsTiles
            ? CGRect(x: picture.minX + 2, y: picture.minY + 2, width: badge, height: badge)
            : picture.insetBy(dx: picture.width * 0.12, dy: picture.height * 0.12)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.frame = picture
        let gap: CGFloat = 6
        let w = (picture.width - gap * 3) / 2, h = (picture.height - gap * 3) / 2
        for (i, tile) in tiles.enumerated() {
            tile.frame = CGRect(x: gap + CGFloat(i % 2) * (w + gap), y: gap + CGFloat(1 - i / 2) * (h + gap), width: w, height: h)
        }
        CATransaction.commit()
    }

    private func setTiles(shown: Bool) {
        showsTiles = shown
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.isHidden = !shown
        CATransaction.commit()
        view.needsLayout = true
    }

    private func setTile(_ i: Int, _ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tiles[i].contents = image
        CATransaction.commit()
    }

    /// 計測用:フォルダの中の画像が何枚見えているか
    var tileCount: Int { showsTiles ? tiles.filter { $0.contents != nil }.count : 0 }

    /// 計測用:中の画像を調べ終えて、すべて見えているか
    private var expectedTiles: Int?
    var knowsTiles: Bool { !isFolder || expectedTiles != nil }
    var areTilesReady: Bool { !isFolder || expectedTiles == tiles.filter { $0.contents != nil }.count }

    private func reset(name: String, isFolder: Bool) {
        stopLoading()
        expectedTiles = nil
        self.isFolder = isFolder
        file = nil
        label.stringValue = name
        label.isHidden = isMosaic && !isFolder
        label.textColor = isMosaic ? .white : .labelColor
        plate.cornerRadius = isMosaic ? 0 : 8
        view.toolTip = isMosaic && !isFolder ? nil : name
        updateFlags()
        view.setAccessibilityLabel(isFolder ? "フォルダ \(name)" : name)
        broken.isHidden = true
        folderIcon.isHidden = !isFolder
        tiles.indices.forEach { setTile($0, nil) }
        setTiles(shown: false)
        imageLayer.contents = nil
    }

    func show(folder: URL) {
        reset(name: folder.lastPathComponent, isFolder: true)
        // 前に見た内容がすぐ来て、中身が変わっていればもう一度来る
        previewTicket = FolderPreviews.shared.request(folder) { [weak self] files, isSaved in
            guard let self else { return }
            self.expectedTiles = files.count
            self.tileTickets.forEach { Library.tiles.cancel($0) }
            (files.count..<self.tiles.count).forEach { self.setTile($0, nil) }
            self.setTiles(shown: !files.isEmpty)
            self.tileTickets = files.enumerated().map { i, file in
                Library.tiles.request(file, isSaved: isSaved) { [weak self] in self?.setTile(i, $0) }
            }
        }
    }

    func show(_ file: ImageFile) {
        reset(name: file.name, isFolder: false)
        self.file = file
        updateFlags()
        ticket = Library.thumbnails.request(file) { [weak self] image in
            guard let self, self.file == file else { return }
            self.imageLayer.contents = image
            self.broken.isHidden = image != nil
            self.playMark.isHidden = !file.isVideo || image == nil
        }
    }

    func updateFlags() {
        badges.flags = isMosaic ? [] : file.map { Flags.store.flags(of: $0.flagPath) } ?? []
        view.needsLayout = true
    }

    /// 計測用
    var shownFlags: [Int] { badges.flags }

    private func updateSelection() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let isTarget = highlightState == .asDropTarget
        selectionFrame.isHidden = !(isTarget || isSelected && isMosaic)
        CATransaction.commit()
        view.layer?.backgroundColor = isMosaic ? NSColor(white: 0.14, alpha: 1).cgColor
            : isSelected || isTarget ? NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor : nil
    }

    func stopLoading() {
        if let ticket { Library.thumbnails.cancel(ticket) }
        ticket = nil
        if let previewTicket { FolderPreviews.shared.cancel(previewTicket) }
        previewTicket = nil
        tileTickets.forEach { Library.tiles.cancel($0) }
        tileTickets = []
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        stopLoading()
        file = nil
        imageLayer.contents = nil
    }

    override var isSelected: Bool { didSet { updateSelection() } }
    /// ドラッグしてきたものを、このフォルダが受け取れるとき
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }

    /// ドラッグ中に見せる小さな絵
    override var draggingImageComponents: [NSDraggingImageComponent] {
        let part = NSDraggingImageComponent(key: .icon)
        var size = NSSize(width: 110, height: 110)
        if let contents = imageLayer.contents {
            let image = contents as! CGImage
            let scale = 110 / CGFloat(max(image.width, image.height, 1))
            size = NSSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            part.contents = NSImage(cgImage: image, size: size)
        } else {
            part.contents = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        }
        part.frame = NSRect(origin: .zero, size: size)
        return [part]
    }
}

/// サムネイルの一覧。フォルダを先に、そのあとに画像を並べる。
final class GridController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    var onOpen: ((Int) -> Void)?
    var onOpenFolder: ((URL) -> Void)?
    /// フォルダを右クリックしたときのメニュー
    var folderMenu: ((URL) -> NSMenu)?
    /// ファイルのメニューに足す項目
    var onDelete: (() -> Void)?
    var fileMenuExtras: (([ImageFile]) -> [NSMenuItem])?
    /// ファイルをフォルダの上に落としたとき
    var onDrop: ((URL, [ImageFile]) -> Void)?
    private(set) var folders: [URL] = []
    /// 画像だけの並び。画像ウィンドウの「次へ・前へ」はこれを使う。
    private(set) var files: [ImageFile] = []
    private let grid = GridView()
    private let layout = NSCollectionViewFlowLayout()
    private let mosaic = MosaicLayout()
    private let ratios = AspectRatios()
    private(set) var isMosaic = Settings.isMosaic
    /// 敷き詰め表示では、縦横比が分かった画像から順に出す
    private var shownFiles: Int { isMosaic ? mosaic.ratios.count - folders.count : files.count }
    private var emptyText: String?
    private let message = NSTextField(wrappingLabelWithString: "")

    override func loadView() {
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        applySize(Settings.thumbnailSize)
        grid.collectionViewLayout = isMosaic ? mosaic : layout
        grid.allowsMultipleSelection = true
        grid.isSelectable = true
        grid.allowsEmptySelection = true
        paintBackground()
        grid.registerForDraggedTypes([FileDrag.type])
        grid.setDraggingSourceOperationMask(.move, forLocal: true)
        grid.setDraggingSourceOperationMask([], forLocal: false)
        grid.register(ThumbnailItem.self, forItemWithIdentifier: ThumbnailItem.id)
        grid.dataSource = self
        grid.delegate = self
        grid.onOpen = { [weak self] item in
            guard let self else { return }
            if item < self.folders.count {
                self.onOpenFolder?(self.folders[item])
            } else {
                self.onOpen?(item - self.folders.count)
            }
        }
        grid.onFlag = { [weak self] in
            guard let self else { return }
            Flags.toggle($0, self.selectedFiles)
        }
        grid.onMenu = { [weak self] in self?.menu(for: $0) }
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFlags), name: Flags.didChange, object: nil)
        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 15)
        let root = NSView()
        for v in [scroll, message] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            message.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -60),
        ])
        view = root
    }

    private func url(at item: Int) -> URL? {
        if item < folders.count { return folders[item] }
        return item - folders.count < files.count ? files[item - folders.count].url : nil
    }

    var selectedFiles: [ImageFile] {
        grid.selectionIndexPaths.map { $0.item - folders.count }.filter { files.indices.contains($0) }.sorted().map { files[$0] }
    }

    private func menu(for item: Int) -> NSMenu? {
        if item < folders.count { return folderMenu?(folders[item]) }
        let files = selectedFiles
        guard !files.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = NSMenuItem(title: files.count == 1 ? "フラグ" : "\(files.count)個のファイルのフラグ", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        Flags.menuItems(for: files).forEach(menu.addItem)
        let extras = fileMenuExtras?(files) ?? []
        if !extras.isEmpty { menu.addItem(.separator()) }
        extras.forEach(menu.addItem)
        menu.addItem(.separator())
        let delete = ActionItem(files.count == 1 ? "削除…" : "\(files.count)個のファイルを削除…") { [weak self] in self?.onDelete?() }
        delete.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        menu.addItem(delete)
        return menu
    }

    @objc private func refreshFlags() {
        for case let item as ThumbnailItem in grid.visibleItems() { item.updateFlags() }
    }

    func show(folders: [URL], files: [ImageFile], message text: String?, keepPosition: Bool) {
        // 並べ直す前に呼んでおかないと、フォルダの中の画像が古いまま出る
        FolderPreviews.shared.recheckAll()
        update(keepPosition: keepPosition) {
            self.folders = folders
            self.files = files
            emptyText = text
        }
        loadRatios()
        Library.thumbnails.preload(files)
    }

    func setMosaic(_ on: Bool) {
        guard on != isMosaic else { return }
        // 切り替えても、見ていたあたりの画像が見えるようにする
        let top = grid.indexPathsForVisibleItems().map { $0.item - folders.count }.filter { $0 >= 0 }.min()
        update(keepPosition: false) {
            isMosaic = on
            grid.collectionViewLayout = on ? mosaic : layout
            paintBackground()
        }
        loadRatios()
        if let top, top > 0, top < shownFiles { grid.scrollToItems(at: [IndexPath(item: top + folders.count, section: 0)], scrollPosition: .top) }
    }

    /// 選択と、必要なら位置も保ったまま、並びを入れ替える
    private func update(keepPosition: Bool, _ change: () -> Void) {
        let selected = Set(grid.selectionIndexPaths.compactMap { url(at: $0.item) })
        let origin = grid.enclosingScrollView?.contentView.bounds.origin ?? .zero
        change()
        mosaic.ratios = isMosaic ? folders.map { _ in 1 } + ratios.ready(files) : []
        // フォルダだけのときに、巨大にならないようにする
        mosaic.cap = files.isEmpty ? 1.2 : 2.5
        message.stringValue = emptyText ?? ""
        message.isHidden = emptyText == nil
        grid.reloadData()
        grid.collectionViewLayout?.invalidateLayout()
        grid.layoutSubtreeIfNeeded()
        grid.scroll(keepPosition ? origin : .zero)
        if !selected.isEmpty {
            let paths = (0..<(folders.count + shownFiles)).filter { url(at: $0).map(selected.contains) == true }
            grid.selectionIndexPaths = Set(paths.map { IndexPath(item: $0, section: 0) })
        }
    }

    /// 敷き詰め表示では、画像の間から見える下地が黒い線になる
    private func paintBackground() { grid.backgroundColors = [isMosaic ? .black : .controlBackgroundColor] }

    private func loadRatios() {
        guard isMosaic, shownFiles < files.count else { ratios.cancel(); return }
        ratios.load(files) { [weak self] in self?.update(keepPosition: true) {} }
    }

    func applySize(_ size: Double) {
        layout.itemSize = NSSize(width: size, height: size + ThumbnailItem.labelHeight)
        mosaic.rowHeight = size
        mosaic.invalidateLayout()
    }

    /// 計測用:右クリックのメニュー
    func menuAt(_ item: Int) -> NSMenu? {
        let f = frame(item), p = grid.convert(CGPoint(x: f.midX, y: f.midY), to: nil)
        guard let window = grid.window, let event = NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return nil }
        return grid.menu(for: event)
    }

    func focus() { view.window?.makeFirstResponder(grid) }

    /// 計測用:いま見えているサムネイルがすべて出そろったか
    var isVisiblePartReady: Bool {
        let items = grid.visibleItems().compactMap { $0 as? ThumbnailItem }
        return !items.isEmpty && items.allSatisfy(\.hasImage)
    }
    /// 計測用:見えているフォルダの数と、タイルが出そろった数
    var tileProgress: (folders: Int, known: Int, ready: Int) {
        let items = grid.visibleItems().compactMap { $0 as? ThumbnailItem }.filter { $0.file == nil }
        return (items.count, items.filter(\.knowsTiles).count, items.filter(\.areTilesReady).count)
    }
    func itemCenter(_ item: Int) -> CGPoint {
        let r = grid.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.frame ?? .zero
        return grid.convert(CGPoint(x: r.midX, y: r.midY), to: nil)
    }
    func tileCount(_ item: Int) -> Int { (grid.item(at: item) as? ThumbnailItem)?.tileCount ?? 0 }
    func shownFlags(_ item: Int) -> [Int] { (grid.item(at: item) as? ThumbnailItem)?.shownFlags ?? [] }
    var itemCount: Int { grid.numberOfItems(inSection: 0) }
    func frame(_ item: Int) -> CGRect { grid.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.frame ?? .zero }
    func select(_ items: [Int]) { grid.selectionIndexPaths = Set(items.map { IndexPath(item: $0, section: 0) }) }
    var width: CGFloat { grid.bounds.width }
    var visibleCount: Int { grid.visibleItems().count }
    func scroll(to index: Int) { grid.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .top) }

    func collectionView(_ v: NSCollectionView, numberOfItemsInSection section: Int) -> Int { folders.count + shownFiles }

    func collectionView(_ v: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = v.makeItem(withIdentifier: ThumbnailItem.id, for: indexPath) as! ThumbnailItem
        item.isMosaic = isMosaic
        if indexPath.item < folders.count {
            item.show(folder: folders[indexPath.item])
        } else {
            item.show(files[indexPath.item - folders.count])
        }
        return item
    }

    // MARK: ドラッグでの移動

    func collectionView(_ v: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        let i = indexPath.item - folders.count
        guard files.indices.contains(i) else { return nil }
        let item = NSPasteboardItem()
        item.setString(files[i].url.path, forType: FileDrag.type)
        return item
    }

    func collectionView(_ v: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                        forItemsAt indexPaths: Set<IndexPath>) {
        beginDrag(indexPaths.map(\.item))
        session.draggingFormation = .stack
        // つかんだ絵で行き先が隠れないよう、カーソルの右下に寄せる
        session.enumerateDraggingItems(options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            let size = item.imageComponents?.first?.frame.size ?? NSSize(width: 110, height: 110)
            item.draggingFrame = NSRect(x: screenPoint.x + 10, y: screenPoint.y - size.height - 10, width: size.width, height: size.height)
        }
    }

    /// 計測用:カーソルの位置に落としたときの動き
    func simulateDrop(_ info: NSDraggingInfo) -> Bool {
        var path = NSIndexPath(forItem: 0, inSection: 0), operation = NSCollectionView.DropOperation.before
        guard collectionView(grid, validateDrop: info, proposedIndexPath: &path, dropOperation: &operation) == .move else { return false }
        return collectionView(grid, acceptDrop: info, indexPath: path as IndexPath, dropOperation: operation)
    }

    func beginDrag(_ items: [Int]) {
        FileDrag.files = items.map { $0 - folders.count }.filter(files.indices.contains).sorted().map { files[$0] }
    }

    func collectionView(_ v: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                        dragOperation operation: NSDragOperation) { FileDrag.files = [] }

    func collectionView(_ v: NSCollectionView, validateDrop info: NSDraggingInfo,
                        proposedIndexPath path: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation operation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard let hit = grid.indexPathForItem(at: grid.convert(info.draggingLocation, from: nil)),
              hit.item < folders.count, FileDrag.accepts(folders[hit.item]) else { return [] }
        path.pointee = hit as NSIndexPath
        operation.pointee = .on
        return .move
    }

    func collectionView(_ v: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath,
                        dropOperation: NSCollectionView.DropOperation) -> Bool {
        guard dropOperation == .on, folders.indices.contains(indexPath.item), FileDrag.accepts(folders[indexPath.item]) else { return false }
        onDrop?(folders[indexPath.item], FileDrag.files)
        return true
    }

    func collectionView(_ v: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        // 通り過ぎた分は後回しにするが、先読みの対象としては残す
        guard let item = item as? ThumbnailItem else { return }
        if item.file == nil { item.stopLoading(); return }
        guard let file = item.file, !item.hasImage else { return }
        item.stopLoading()
        if files.contains(file) { Library.thumbnails.preload(files) }
    }
}
