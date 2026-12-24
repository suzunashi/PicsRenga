import AppKit

/// 「?」のボタン。マウスを乗せると、すぐにマウス操作の説明を出す。
final class MouseHelpButton: NSButton {
    private var popover: NSPopover?

    init() {
        super.init(frame: .zero)
        title = ""
        bezelStyle = .helpButton
        refusesFirstResponder = true
        setAccessibilityLabel("マウス操作の説明")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let lines = [("ホイール", "前の画像 / 次の画像"),
                                ("左ボタンを押しながらホイール", "拡大 / 縮小"),
                                ("拡大中にドラッグ", "見る場所を動かす"),
                                ("ダブルクリック", "全体表示 / 実寸表示"),
                                ("右クリック", "削除のメニュー")]

    override func accessibilityHelp() -> String? {
        Self.lines.map { "\($0.0): \($0.1)" }.joined(separator: "、")
    }

    override func mouseEntered(with event: NSEvent) { showHelp() }
    override func mouseExited(with event: NSEvent) { hideHelp() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { hideHelp() }
    }

    func showHelp() {
        guard popover == nil, window != nil else { return }
        let heading = NSTextField(labelWithString: "マウスの操作")
        heading.font = .boldSystemFont(ofSize: 13)
        let grid = NSGridView(views: Self.lines.map { operation, effect in
            let left = NSTextField(labelWithString: operation), right = NSTextField(labelWithString: effect)
            left.textColor = .secondaryLabelColor
            return [left, right]
        })
        grid.rowSpacing = 7
        grid.columnSpacing = 18
        let stack = NSStackView(views: [heading, grid])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
        ])
        let content = NSViewController()
        content.view = root
        let shown = NSPopover()
        shown.behavior = .applicationDefined
        shown.animates = false
        shown.contentViewController = content
        shown.contentSize = root.fittingSize
        shown.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        popover = shown
    }

    func hideHelp() {
        popover?.close()
        popover = nil
    }

    /// 計測用
    var helpWindow: NSWindow? { popover?.contentViewController?.view.window }
}
