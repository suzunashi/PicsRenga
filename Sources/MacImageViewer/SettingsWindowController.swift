import AppKit
import ViewerCore

/// 縮小画像の一時保存(キャッシュ)の設定
final class SettingsWindowController: NSWindowController {
    private let path = NSTextField(labelWithString: "")
    private let usage = NSTextField(labelWithString: "")
    private let limit = NSPopUpButton()
    private let clearButton = NSButton(title: "すべて消去", target: nil, action: nil)
    private let limits = [1, 2, 5, 10, 20, 50, 0]
    private var timer: Timer?

    init() {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "設定"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        path.lineBreakMode = .byTruncatingMiddle
        path.widthAnchor.constraint(equalToConstant: 380).isActive = true
        limit.addItems(withTitles: limits.map { $0 == 0 ? "上限なし" : "\($0) GB" })
        limit.target = self
        limit.action = #selector(limitChanged)
        clearButton.target = self
        clearButton.action = #selector(clear)
        let change = NSButton(title: "変更…", target: self, action: #selector(changeLocation))
        let reset = NSButton(title: "標準の場所に戻す", target: self, action: #selector(resetLocation))
        func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }
        let note = NSTextField(wrappingLabelWithString:
            "一覧を速く表示するための縮小画像です。消しても元の画像には影響しません。上限を超えると、長く見ていないものから自動で消します。保存先を変えると、前の保存先の縮小画像は消えます。")
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: 11)
        note.preferredMaxLayoutWidth = 470
        let form = NSGridView(views: [
            [label("保存先:"), path],
            [NSGridCell.emptyContentView, NSStackView(views: [change, reset])],
            [label("使っている容量:"), NSStackView(views: [usage, clearButton])],
            [label("容量の上限:"), limit],
        ])
        form.column(at: 0).xPlacement = .trailing
        form.rowAlignment = .firstBaseline
        form.rowSpacing = 12
        let title = label("縮小画像の一時保存(キャッシュ)")
        title.font = .boldSystemFont(ofSize: 13)
        let stack = NSStackView(views: [title, form, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, self.window?.isVisible == true else { timer.invalidate(); return }
            self.refresh()
        }
    }

    func refresh() {
        let store = Library.store
        path.stringValue = store.base.path + (store.isAvailable ? "" : "(いまは使えません)")
        path.toolTip = store.base.path
        usage.stringValue = ByteCountFormatter.string(fromByteCount: store.usage, countStyle: .file)
        limit.selectItem(at: limits.firstIndex(of: Settings.cacheLimitGB) ?? 2)
    }

    @objc private func limitChanged() {
        Settings.cacheLimitGB = limits[limit.indexOfSelectedItem]
        Library.store.limit = Int64(Settings.cacheLimitGB) * Settings.gigabyte
    }

    @objc private func clear() {
        clearButton.isEnabled = false
        Library.store.clear { [weak self] in
            self?.clearButton.isEnabled = true
            self?.refresh()
        }
    }

    @objc private func changeLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "ここに保存"
        panel.message = "選んだフォルダの中に「\(ThumbnailStore.folderName)」というフォルダを作ります"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] in
            guard $0 == .OK, let url = panel.url else { return }
            self?.move(to: url)
        }
    }

    @objc private func resetLocation() { move(to: Settings.defaultCacheBase) }

    private func move(to url: URL) {
        guard FileManager.default.isWritableFile(atPath: url.path) else {
            let alert = NSAlert()
            alert.messageText = "このフォルダには保存できません"
            alert.informativeText = "書き込みができるフォルダを選んでください。"
            if let window { alert.beginSheetModal(for: window) }
            return
        }
        Settings.cacheBase = url
        Library.store.move(to: url) { [weak self] in self?.refresh() }
        refresh()
    }
}
