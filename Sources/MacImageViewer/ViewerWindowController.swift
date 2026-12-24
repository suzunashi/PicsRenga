import AppKit
import ViewerCore

/// 一枚絵ウィンドウ。画像や動画を1つずつ大きく表示する
final class ViewerWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    var onClose: (() -> Void)?
    var onDelete: ((ImageFile) -> Void)?
    /// 削除のために、開いていた動画を手放したか
    private var isReleased = false
    let canvas = ImageCanvas()
    private var files: [ImageFile]
    private(set) var index: Int
    private(set) var isFullShown = false
    private(set) var noticeText: String?
    private var thumbTicket: KeyedLoader<CGImage>.Ticket?
    private var fullTicket: KeyedLoader<FullImage>.Ticket?
    private var requestID = 0
    private let counter = NSTextField(labelWithString: "")
    private let sizeButton = NSButton(title: "実寸表示", target: nil, action: nil)
    private let notice = NSTextField(labelWithString: "")
    private let noticeBox = NSVisualEffectView()
    private let failure = NSTextField(labelWithString: "この画像を開けませんでした")
    private var arrows: [NSButton] = []
    private var hideNotice: DispatchWorkItem?
    private var shownArrows = Set<NSButton>()
    /// ボタンの端からの距離。近づいたら出し、十分に離れたら消す。間の距離ではちらつかないよう変えない。
    private static let showDistance: CGFloat = 120, hideDistance: CGFloat = 220

    private let filmstrip: Filmstrip
    private let resetButton = NSButton(title: "リセット", target: nil, action: nil)
    private let expandButton = NSButton(title: "拡げる", target: nil, action: nil)
    private let stripButton = NSButton(title: "サムネイル", target: nil, action: nil)
    let helpButton = MouseHelpButton()
    private var canvasLeading: NSLayoutConstraint!
    private var canvasBottom: NSLayoutConstraint!
    let video = VideoController()
    private let badges = FlagBadges(overlay: false)
    private let flagButton = NSButton(title: "フラグ", target: nil, action: nil)

    /// previous があれば、少しずらして重ならないように開く
    init(files: [ImageFile], index: Int, previous: NSWindow?) {
        self.files = files
        self.index = index
        filmstrip = Filmstrip(files: files, index: index)
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        let size = NSSize(width: min(1200, area.width * 0.85), height: min(800, area.height * 0.85))
        let frame = NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.setFrame(frame, display: false)
        if let previous, !previous.isZoomed, previous.screen == screen {
            let corner = NSPoint(x: previous.frame.minX, y: previous.frame.maxY)
            window.setFrameTopLeftPoint(corner)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: corner))
            if !area.contains(window.frame) { window.setFrame(frame, display: false) }
        }
        window.minSize = NSSize(width: 960, height: 420)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior.insert(.fullScreenPrimary)
        super.init(window: window)
        window.delegate = self
        buildControls(window)
        canvas.onStep = { [weak self] in self?.move($0) }
        canvas.onModeChange = { [weak self] in
            self?.sizeButton.title = $0 == .fit ? "実寸表示" : "全体表示"
            self?.resetButton.isEnabled = $0 != .fit
        }
        canvas.onMouse = { [weak self] in self?.updateArrows(mouse: $0) }
        canvas.onKey = { [weak self] event in
            guard let self else { return false }
            if let flag = Flags.flag(for: event) {
                if !event.isARepeat { Flags.toggle(flag, [self.files[self.index]]) }
                return true
            }
            return self.handleVideoKey(event)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(updateFlags), name: Flags.didChange, object: nil)
        video.onReady = { [weak self] size in
            guard let self else { return }
            self.canvas.showVideo(self.video.player, pixelSize: size)
            self.isFullShown = true
        }
        video.onFailure = { [weak self] in self?.showFailure("この動画を再生できませんでした") }
        filmstrip.onPick = { [weak self] in self?.jump($0) }
        window.makeFirstResponder(canvas)
        window.contentView?.layoutSubtreeIfNeeded()
        showCurrent(direction: 1)
        // 開いた時点でマウスが近くにあれば、動かさなくても出す
        updateArrows(mouse: canvas.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildControls(_ window: NSWindow) {
        // 押し続けると、続けて動く
        func hold(_ button: NSButton, _ action: Selector) {
            button.target = self
            button.action = action
            button.isContinuous = true
            button.setPeriodicDelay(0.4, interval: 0.12)
            button.sendAction(on: [.leftMouseDown, .periodic])
            button.refusesFirstResponder = true
        }
        func button(_ title: String, _ symbol: String, _ tip: String) -> NSButton {
            let b = NSButton(title: title, target: nil, action: nil)
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            b.toolTip = tip
            if title.isEmpty { b.setAccessibilityLabel(tip) }
            return b
        }
        let previous = button("前へ", "chevron.left", "前の画像(←)")
        let next = button("次へ", "chevron.right", "次の画像(→)")
        next.imagePosition = .imageTrailing
        let smaller = button("", "minus.magnifyingglass", "縮小")
        let larger = button("", "plus.magnifyingglass", "拡大")
        let delete = button("", "trash", "このファイルを削除(⌘⌫)")
        delete.target = self
        delete.action = #selector(deleteFiles(_:))
        delete.refusesFirstResponder = true
        let menu = NSMenu()
        let item = NSMenuItem(title: "削除…", action: #selector(deleteFiles(_:)), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        menu.addItem(item)
        canvas.menu = menu
        hold(previous, #selector(showPrevious(_:)))
        hold(next, #selector(showNext(_:)))
        hold(smaller, #selector(zoomOut(_:)))
        hold(larger, #selector(zoomIn(_:)))
        for (b, action, tip) in [(resetButton, #selector(resetZoom(_:)), "拡大・縮小をリセットして、全体を表示"),
                                 (sizeButton, #selector(toggleActualSize(_:)), "全体表示と実寸表示を切り替え"),
                                 (expandButton, #selector(toggleExpanded(_:)), "ウィンドウを画面いっぱいに拡げる/戻す"),
                                 (flagButton, #selector(showFlagMenu), "フラグを付ける/外す(数字キー1〜0)"),
                                 (stripButton, #selector(toggleFilmstrip(_:)), "前後のサムネイルを表示/非表示")] {
            b.target = self
            b.action = action
            b.toolTip = tip
            b.refusesFirstResponder = true
        }
        stripButton.setButtonType(.pushOnPushOff)
        stripButton.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: nil)
        stripButton.imagePosition = .imageLeading
        expandButton.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
        expandButton.imagePosition = .imageLeading
        resetButton.isEnabled = false
        counter.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        counter.textColor = .secondaryLabelColor
        counter.alignment = .center
        counter.widthAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true
        sizeButton.widthAnchor.constraint(equalToConstant: 80).isActive = true
        expandButton.widthAnchor.constraint(equalToConstant: 100).isActive = true
        let bar = NSStackView()
        flagButton.image = NSImage(systemSymbolName: "flag", accessibilityDescription: nil)
        flagButton.imagePosition = .imageLeading
        bar.setViews([stripButton, delete, flagButton, badges], in: .leading)
        bar.setViews([previous, counter, next], in: .center)
        bar.setViews([smaller, larger, resetButton, sizeButton, expandButton, helpButton], in: .trailing)
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        for case let b as NSButton in bar.views where b !== helpButton { b.bezelStyle = .push }

        let root = NSView()
        for v in [bar, filmstrip, canvas, video.bar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        canvasBottom = canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        canvasLeading = canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 38),
            filmstrip.topAnchor.constraint(equalTo: bar.bottomAnchor),
            filmstrip.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            filmstrip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            filmstrip.widthAnchor.constraint(equalToConstant: Filmstrip.width),
            canvas.topAnchor.constraint(equalTo: bar.bottomAnchor),
            canvasBottom,
            video.bar.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            video.bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            video.bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            video.bar.heightAnchor.constraint(equalToConstant: VideoController.barHeight),
            canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvasLeading,
        ])
        // 部品の並びに押されてウィンドウの大きさが変わらないようにする
        let size = window.frame
        window.contentView = root
        window.setFrame(size, display: false)
        applyFilmstrip()

        // 画像の左右に重ねる大きなボタン。マウスが近くにあるときだけ見せる。
        for (symbol, name, action) in [("chevron.left", "前へ", #selector(showPrevious(_:))),
                                       ("chevron.right", "次へ", #selector(showNext(_:)))] {
            let button = NSButton()
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
                .withSymbolConfiguration(.init(pointSize: 24, weight: .semibold))
            button.isBordered = false
            button.contentTintColor = .white
            button.wantsLayer = true
            button.layer?.backgroundColor = NSColor(white: 0, alpha: 0.45).cgColor
            button.layer?.cornerRadius = 28
            button.alphaValue = 0
            hold(button, action)
            button.translatesAutoresizingMaskIntoConstraints = false
            canvas.addSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 56),
                button.heightAnchor.constraint(equalToConstant: 56),
                button.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
                symbol == "chevron.left"
                    ? button.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: 20)
                    : button.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -20),
            ])
            arrows.append(button)
        }

        noticeBox.material = .hudWindow
        noticeBox.appearance = NSAppearance(named: .darkAqua)
        noticeBox.state = .active
        noticeBox.wantsLayer = true
        noticeBox.layer?.cornerRadius = 12
        noticeBox.alphaValue = 0
        notice.font = .systemFont(ofSize: 18, weight: .medium)
        failure.font = .systemFont(ofSize: 16)
        failure.textColor = .lightGray
        failure.isHidden = true
        for v in [noticeBox, failure, notice] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        noticeBox.addSubview(notice)
        canvas.addSubview(failure)
        canvas.addSubview(noticeBox)
        NSLayoutConstraint.activate([
            noticeBox.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            noticeBox.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 48),
            notice.leadingAnchor.constraint(equalTo: noticeBox.leadingAnchor, constant: 24),
            notice.trailingAnchor.constraint(equalTo: noticeBox.trailingAnchor, constant: -24),
            notice.topAnchor.constraint(equalTo: noticeBox.topAnchor, constant: 14),
            notice.bottomAnchor.constraint(equalTo: noticeBox.bottomAnchor, constant: -14),
            failure.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            failure.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
        ])
    }

    // MARK: 画像の切り替え

    func move(_ delta: Int) {
        guard files.count > 1 else { show(notice: "このフォルダの画像は1枚だけです"); return }
        let (next, wrap) = step(from: index, by: delta, count: files.count)
        index = next
        filmstrip.move(by: delta)
        showCurrent(direction: delta)
        switch wrap {
        case .toFirst: show(notice: "最後の画像まで見たので、最初の画像に戻りました")
        case .toLast: show(notice: "最初の画像まで戻ったので、最後の画像に移りました")
        case .none: break
        }
    }

    /// 左端のサムネイルで選んだ画像へ移る
    private func jump(_ offset: Int) {
        index = ((index + offset) % files.count + files.count) % files.count
        filmstrip.move(by: offset)
        showCurrent(direction: offset.signum())
    }

    private func applyFilmstrip() {
        let shown = Settings.showsFilmstrip
        canvasLeading.constant = shown ? Filmstrip.width : 0
        filmstrip.setShown(shown)
        stripButton.state = shown ? .on : .off
    }

    private func showCurrent(direction: Int) {
        if let thumbTicket { Library.thumbnails.cancel(thumbTicket) }
        if let fullTicket { Library.fullImages.cancel(fullTicket) }
        thumbTicket = nil
        requestID += 1
        let id = requestID
        let file = files[index]
        window?.title = file.name
        counter.stringValue = "\(index + 1) / \(files.count)"
        failure.isHidden = true
        isFullShown = false
        updateFlags()
        video.close()
        // 動画の操作ボタンは、動画に重ならないよう下に場所を取って置く
        video.bar.isHidden = !file.isVideo
        canvasBottom.constant = file.isVideo ? -VideoController.barHeight : 0
        if file.isVideo { updateArrows(mouse: nil) }

        if let full = Library.fullImages.cached(file) {
            canvas.showFull(full, replacingPlaceholder: false)
            isFullShown = true
        } else {
            canvas.showPlaceholder(Library.thumbnails.cached(file))
            if Library.thumbnails.cached(file) == nil {
                thumbTicket = Library.thumbnails.request(file) { [weak self] image in
                    guard let self, self.requestID == id, !self.isFullShown, let image else { return }
                    self.canvas.showPlaceholder(image)
                }
            }
            if file.isVideo { video.open(file.url) } else { fullTicket = Library.fullImages.request(file) { [weak self] full in
                guard let self, self.requestID == id else { return }
                guard let full else {
                    self.showFailure("この画像を開けませんでした")
                    return
                }
                self.canvas.showFull(full, replacingPlaceholder: self.canvas.viewport.naturalSize != .zero)
                self.isFullShown = true
            } }
        }
        // 進んでいる向きを優先して先読みする
        let ahead = [direction, direction * 2, -direction].map { (index + $0 + files.count * 2) % files.count }
        Library.fullImages.preload(ahead.filter { $0 != index }.map { files[$0] }.filter { !$0.isVideo })
    }

    /// 一覧でファイルを移動したとき、新しい場所に読み替える
    func filesMoved(_ places: [String: URL]) {
        files = files.map { file in
            guard let url = places[file.url.path] else { return file }
            return ImageFile(url: url, modified: file.modified, size: file.size, isRemote: file.isRemote, flagPath: FileMover.realPath(url))
        }
        filmstrip.files = files
        updateFlags()
    }

    @objc func deleteFiles(_ sender: Any?) { onDelete?(files[index]) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(deleteFiles(_:)) || window?.attachedSheet == nil
    }

    /// 再生中の動画をつかんだままだと、NASで削除に失敗することがある
    func willDelete(_ paths: Set<String>) {
        guard files[index].isVideo, paths.contains(files[index].flagPath) else { return }
        video.close()
        isReleased = true
    }

    func filesDeleted(_ paths: Set<String>) {
        let isGone = paths.contains(files[index].flagPath)
        let wasReleased = isReleased
        isReleased = false
        guard files.contains(where: { paths.contains($0.flagPath) }) else {
            if wasReleased { showCurrent(direction: 1) }
            return
        }
        index -= files[..<index].filter { paths.contains($0.flagPath) }.count
        files.removeAll { paths.contains($0.flagPath) }
        guard !files.isEmpty else { close(); return }
        let wraps = index >= files.count
        if wraps { index = 0 }
        filmstrip.reset(files: files, index: index)
        guard isGone || wasReleased else {
            counter.stringValue = "\(index + 1) / \(files.count)"
            return
        }
        showCurrent(direction: 1)
        if isGone { show(notice: wraps ? "最後の画像を削除したので、最初の画像に移りました" : "削除して、次の画像に移りました") }
    }

    @objc private func updateFlags() { badges.flags = Flags.store.flags(of: files[index].flagPath) }

    @objc private func showFlagMenu() {
        let menu = NSMenu()
        Flags.menuItems(for: [files[index]]).forEach(menu.addItem)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: flagButton.bounds.maxY + 4), in: flagButton)
    }

    /// 計測用
    var shownFlags: [Int] { badges.flags }

    private func showFailure(_ text: String) {
        canvas.showPlaceholder(nil)
        failure.stringValue = text
        failure.isHidden = false
        isFullShown = true
    }

    private func handleVideoKey(_ event: NSEvent) -> Bool {
        guard files[index].isVideo else { return false }
        switch event.charactersIgnoringModifiers {
        case " ": if !event.isARepeat { video.togglePlay() }
        case ",": video.stepBack()
        case ".": video.stepForward()
        default: return false
        }
        return true
    }

    private func show(notice text: String) {
        noticeText = text
        notice.stringValue = text
        hideNotice?.cancel()
        noticeBox.animator().alphaValue = 1
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.4
                self?.noticeBox.animator().alphaValue = 0
            }
        }
        hideNotice = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    func updateArrows(mouse: CGPoint?) {
        // 動画には重ねない。前後の移動は上の列のボタンで行う。
        let mouse = files[index].isVideo ? nil : mouse
        for button in arrows {
            let distance = mouse.map {
                hypot(max(button.frame.minX - $0.x, 0, $0.x - button.frame.maxX),
                      max(button.frame.minY - $0.y, 0, $0.y - button.frame.maxY))
            } ?? .infinity
            let isShown = shownArrows.contains(button)
            guard isShown ? distance > Self.hideDistance : distance < Self.showDistance else { continue }
            if isShown { shownArrows.remove(button) } else { shownArrows.insert(button) }
            NSAnimationContext.runAnimationGroup {
                $0.duration = isShown ? 0.5 : 0.15
                button.animator().alphaValue = isShown ? 0 : 1
            }
        }
    }

    /// 計測用:左右のボタンが見えているか
    var arrowVisibility: [Bool] { arrows.map { $0.alphaValue > 0.5 } }

    @objc func showNext(_ sender: Any?) { move(1) }
    @objc func showPrevious(_ sender: Any?) { move(-1) }
    @objc func toggleActualSize(_ sender: Any?) { canvas.toggleActualSize() }

    @objc func zoomIn(_ sender: Any?) { canvas.zoom(by: 1.25) }
    @objc func zoomOut(_ sender: Any?) { canvas.zoom(by: 0.8) }
    @objc func resetZoom(_ sender: Any?) { canvas.resetZoom() }
    @objc func toggleExpanded(_ sender: Any?) { window?.zoom(nil) }

    @objc func toggleFilmstrip(_ sender: Any?) {
        Settings.showsFilmstrip = filmstrip.isHidden
        applyFilmstrip()
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        window.screen?.visibleFrame ?? newFrame
    }

    func windowDidResize(_ notification: Notification) {
        expandButton.title = window?.isZoomed == true ? "元に戻す" : "拡げる"
    }

    /// 計測用
    var strip: Filmstrip { filmstrip }

    func windowWillClose(_ notification: Notification) {
        requestID += 1
        canvas.stopAnimation()
        filmstrip.stop()
        helpButton.hideHelp()
        video.close()
        if let thumbTicket { Library.thumbnails.cancel(thumbTicket) }
        if let fullTicket { Library.fullImages.cancel(fullTicket) }
        onClose?()
    }
}
