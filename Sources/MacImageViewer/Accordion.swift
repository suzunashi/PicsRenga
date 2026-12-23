import AppKit

/// 左下に並ぶ、見出しを押すと開閉する一覧。開閉は、次に起動したときも引き継ぐ。
final class Accordion: NSViewController {
    struct Item {
        var icon: NSImage?
        var title: String
        /// 名前のうしろに薄く添える文字
        var detail: String?
        var toolTip: String?
        var isActive = false
        var onSelect: (() -> Void)?
        /// 右クリックのメニュー(名前と動作)
        var menu: [(String, () -> Void)] = []
    }

    private static let rowHeight: CGFloat = 22
    private let heading: String
    private let maxHeight: CGFloat
    /// 1件もないときの説明
    private let hint: String
    private let header = NSButton()
    private let list = FlippedView()
    private var listHeight: NSLayoutConstraint!
    /// 場所が足りなくても、開いている一覧は2行分ほど見せる
    private var leastHeight: NSLayoutConstraint!
    private var isExpanded = false
    private var items: [Item] = []

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    /// 1件分の行。ウィンドウが前面になくても、最初のクリックで反応する。
    private final class Row: NSButton {
        var isActive = false { didSet { paint(hover: false) } }
        private func paint(hover: Bool) {
            layer?.backgroundColor = isActive ? NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor
                : hover ? NSColor.gray.withAlphaComponent(0.25).cgColor : nil
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { paint(hover: true) }
        override func mouseExited(with event: NSEvent) { paint(hover: false) }
    }

    init(heading: String, hint: String, maxHeight: CGFloat) {
        self.heading = heading
        self.hint = hint
        self.maxHeight = maxHeight
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        header.title = " " + heading
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.contentTintColor = .secondaryLabelColor
        header.isBordered = false
        header.alignment = .left
        header.imagePosition = .imageLeading
        header.refusesFirstResponder = true
        header.target = self
        header.action = #selector(toggle)
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderColor = .separatorColor
        box.fillColor = .quaternarySystemFill
        box.contentViewMargins = .zero
        let content = box.contentView!
        for v in [header, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        listHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        // 全部を開いて場所が足りないときは、一覧の方を縮めてスクロールさせる
        // (500以上にすると、一覧が縮まずにウィンドウの方が広がってしまう)
        listHeight.priority = .init(480)
        leastHeight = scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
        leastHeight.priority = .init(490)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            header.heightAnchor.constraint(equalToConstant: 28),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            listHeight,
            leastHeight,
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -4),
        ])
        list.autoresizingMask = [.width]
        view = box
        setExpanded(Settings.expandedLists.contains(heading), animated: false)
    }

    @objc private func toggle() {
        setExpanded(!isExpanded, animated: true)
        Settings.expandedLists = Settings.expandedLists.filter { $0 != heading } + (isExpanded ? [heading] : [])
    }

    private var wantedHeight: CGFloat {
        isExpanded ? min(CGFloat(max(items.count, 1)) * Self.rowHeight + 2, maxHeight) : 0
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        isExpanded = expanded
        header.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right",
                               accessibilityDescription: expanded ? "閉じる" : "開く")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        if animated {
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.2
                listHeight.animator().constant = wantedHeight
                leastHeight.animator().constant = min(wantedHeight, 46)
            }
        } else {
            listHeight.constant = wantedHeight
            leastHeight.constant = min(wantedHeight, 46)
        }
    }

    func show(_ items: [Item]) {
        loadViewIfNeeded()
        self.items = items
        listHeight.constant = wantedHeight
        leastHeight.constant = min(wantedHeight, 46)
        list.subviews.forEach { $0.removeFromSuperview() }
        let shown = items.isEmpty ? [Item(title: hint)] : items
        list.setFrameSize(NSSize(width: list.enclosingScrollView?.contentSize.width ?? 0, height: CGFloat(shown.count) * Self.rowHeight))
        for (i, item) in shown.enumerated() {
            let row = Row(frame: NSRect(x: 0, y: CGFloat(i) * Self.rowHeight, width: list.bounds.width, height: Self.rowHeight))
            row.autoresizingMask = [.width]
            row.isBordered = false
            row.wantsLayer = true
            row.layer?.cornerRadius = 4
            row.refusesFirstResponder = true
            row.image = item.icon.map(Self.centered)
            row.imagePosition = item.icon == nil ? .noImage : .imageLeading
            row.alignment = .left
            row.attributedTitle = Self.title(item, isHint: items.isEmpty)
            row.toolTip = item.toolTip
            row.isActive = item.isActive
            row.tag = i
            row.target = self
            row.action = #selector(select(_:))
            row.isEnabled = !items.isEmpty
            if !item.menu.isEmpty {
                let menu = NSMenu()
                item.menu.forEach { menu.addItem(ActionItem($0.0, $0.1)) }
                row.menu = menu
            }
            list.addSubview(row)
        }
    }

    /// 形によって幅が違うので、同じ幅の枠の中央に置いて文字の頭をそろえる
    private static func centered(_ icon: NSImage) -> NSImage {
        let size = NSSize(width: 20, height: rowHeight)
        return NSImage(size: size, flipped: false) { _ in
            icon.draw(in: NSRect(x: (size.width - icon.size.width) / 2, y: (size.height - icon.size.height) / 2,
                                 width: icon.size.width, height: icon.size.height))
            return true
        }
    }

    private static func title(_ item: Item, isHint: Bool) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.firstLineHeadIndent = item.icon == nil ? 6 : 2
        func text(_ s: String, _ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: s, attributes: [.foregroundColor: color, .paragraphStyle: style, .font: NSFont.systemFont(ofSize: isHint ? 11 : 12)])
        }
        let result = NSMutableAttributedString(attributedString: text(item.title, isHint ? .secondaryLabelColor : .labelColor))
        if let detail = item.detail { result.append(text("  " + detail, .secondaryLabelColor)) }
        return result
    }

    @objc private func select(_ sender: NSButton) {
        guard items.indices.contains(sender.tag), let action = items[sender.tag].onSelect else { return }
        // 並びを作り直すことがあるので、ボタンの処理が終わってから動かす
        DispatchQueue.main.async(execute: action)
    }

    /// 計測用:右クリックのメニュー
    func menu(_ row: Int) -> NSMenu? { list.subviews[row].menu }

    /// 計測用:行の中心(ウィンドウ内の座標)
    func rowCenter(_ row: Int) -> CGPoint {
        list.convert(CGPoint(x: 30, y: (CGFloat(row) + 0.5) * Self.rowHeight), to: nil)
    }
}

/// 動作をそのまま持つメニュー項目
final class ActionItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}
