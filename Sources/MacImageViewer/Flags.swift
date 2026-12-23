import AppKit
import ViewerCore

/// 10種類のフラグ。形も色もそれぞれ違う。
enum Flags {
    static let didChange = Notification.Name("flagsDidChange")

    private static let styles: [(symbol: String, color: NSColor, name: String)] = [
        ("heart.fill", .systemRed, "ハート"),
        ("triangle.fill", .systemOrange, "三角"),
        ("star.fill", .systemYellow, "星"),
        ("square.fill", .systemGreen, "四角"),
        ("bolt.fill", .systemCyan, "いなずま"),
        ("circle.fill", .systemBlue, "丸"),
        ("diamond.fill", .systemPurple, "ひし形"),
        ("flag.fill", .systemPink, "旗"),
        ("bookmark.fill", .systemBrown, "しおり"),
        ("hexagon.fill", .systemGray, "六角形"),
    ]

    static let store: FlagStore = {
        // 計測中は、ふだんの記録に触れない
        let folder = DevHarness.isRequested
            ? (DevHarness.cacheBase ?? FileManager.default.temporaryDirectory)
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("local.mac-image-viewer", isDirectory: true)
        let store = FlagStore(file: folder.appendingPathComponent("flags.json"), defaultLabels: styles.map(\.name))
        store.onChange = { NotificationCenter.default.post(name: didChange, object: nil) }
        return store
    }()

    private static let icons: [NSImage] = styles.map { style in
        NSImage(systemSymbolName: style.symbol, accessibilityDescription: style.name)!
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold).applying(.init(paletteColors: [style.color])))!
    }

    static func icon(_ flag: Int) -> NSImage { icons[flag] }

    /// 数字キー 1〜9、0 を、1番目〜10番目のフラグに当てる
    static func flag(for event: NSEvent) -> Int? {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control]),
              let c = event.charactersIgnoringModifiers, c.count == 1, let n = Int(c) else { return nil }
        return n == 0 ? 9 : n - 1
    }

    static func toggle(_ flag: Int, _ files: [ImageFile]) {
        guard !files.isEmpty else { return }
        store.toggle(flag, paths: files.map(\.flagPath))
    }

    /// 付け外しのメニュー項目
    static func menuItems(for files: [ImageFile]) -> [NSMenuItem] {
        let current = files.map { Set(store.flags(of: $0.flagPath)) }
        var items: [NSMenuItem] = (0..<FlagStore.count).map { flag in
            let item = ActionItem(store.label(flag)) { toggle(flag, files) }
            item.image = icon(flag)
            item.keyEquivalent = "\((flag + 1) % 10)"
            item.keyEquivalentModifierMask = []
            let n = current.filter { $0.contains(flag) }.count
            item.state = n == 0 ? .off : n == files.count ? .on : .mixed
            return item
        }
        if current.contains(where: { !$0.isEmpty }) {
            items.append(.separator())
            items.append(ActionItem("フラグをすべて外す") { store.clear(paths: files.map(\.flagPath)) })
        }
        return items
    }
}

/// 付いているフラグを小さく並べて見せる
final class FlagBadges: NSView {
    private static let cell: CGFloat = 18
    private let isOverlay: Bool
    var flags: [Int] = [] {
        didSet {
            guard flags != oldValue else { return }
            isHidden = flags.isEmpty
            setAccessibilityLabel(flags.map(Flags.store.label).joined(separator: "、"))
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// overlay なら、画像の上でも見えるよう暗い下地を敷く
    init(overlay: Bool) {
        isOverlay = overlay
        super.init(frame: .zero)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { size(fitting: .infinity) }

    private func columns(_ width: CGFloat) -> Int { max(1, Int(min(width / Self.cell, CGFloat(flags.count)))) }

    /// 横幅に入りきらなければ折り返す
    func size(fitting width: CGFloat) -> NSSize {
        guard !flags.isEmpty else { return .zero }
        let n = columns(width)
        return NSSize(width: CGFloat(n) * Self.cell, height: CGFloat((flags.count + n - 1) / n) * Self.cell)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isOverlay {
            NSColor(white: 0, alpha: 0.6).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        let n = columns(bounds.width)
        for (i, flag) in flags.enumerated() {
            let icon = Flags.icon(flag)
            let center = CGPoint(x: (CGFloat(i % n) + 0.5) * Self.cell, y: (CGFloat(i / n) + 0.5) * Self.cell)
            icon.draw(in: NSRect(x: center.x - icon.size.width / 2, y: center.y - icon.size.height / 2,
                                 width: icon.size.width, height: icon.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
