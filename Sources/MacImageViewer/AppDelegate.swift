import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var main: MainWindowController!
    private lazy var settings = SettingsWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        buildMenu()
        main = MainWindowController()
        main.showWindow(nil)
        NSApp.activate()
        if DevHarness.isRequested { DevHarness.run(main) } else { main.openInitialFolder() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// 移動の途中では終了しない
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard main.moves.isBusy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "ファイルを移動・削除しています"
        alert.informativeText = "途中でやめても、まだ済んでいないファイルは元の場所に残ります。"
        alert.addButton(withTitle: "終わるのを待って終了")
        alert.addButton(withTitle: "途中でやめて終了")
        alert.addButton(withTitle: "終了しない")
        let answer = alert.runModal()
        if answer == .alertThirdButtonReturn { main.showWindow(nil); return .terminateCancel }
        guard main.moves.isBusy else { return .terminateNow }
        main.moves.onIdle = { NSApp.reply(toApplicationShouldTerminate: true) }
        if answer == .alertSecondButtonReturn { main.moves.stop() }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { Flags.store.waitForSaves() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        main.showWindow(nil)
        return true
    }

    @objc private func showSettings() {
        settings.refresh()
        settings.showWindow(nil)
    }

    @objc private func showMain() { main.showWindow(nil) }

    private func buildMenu() {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            menu.items = items
            let holder = NSMenuItem()
            holder.submenu = menu
            bar.addItem(holder)
            return menu
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            return item
        }
        _ = menu("PicsRenga", [
            item("PicsRengaについて", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("設定…", #selector(showSettings), ",", self),
            .separator(),
            item("PicsRengaを隠す", #selector(NSApplication.hide(_:)), "h"),
            item("PicsRengaを終了", #selector(NSApplication.terminate(_:)), "q"),
        ])
        let delete = item("ファイルを削除…", #selector(MainWindowController.deleteFiles(_:)), "\u{8}")
        _ = menu("ファイル", [
            item("フォルダを開く…", #selector(MainWindowController.chooseFolder(_:)), "o"),
            item("前のフォルダに戻る", #selector(MainWindowController.goBack(_:)), "["),
            item("次のフォルダに進む", #selector(MainWindowController.goForward(_:)), "]"),
            item("上のフォルダへ", #selector(MainWindowController.goToParent(_:)), "\u{F700}"),
            item("お気に入りに登録/解除", #selector(MainWindowController.toggleFavorite(_:)), "d"),
            item("最新の状態に更新", #selector(MainWindowController.reloadFolder(_:)), "r"),
            .separator(),
            delete,
            .separator(),
            item("ウィンドウを閉じる", #selector(NSWindow.performClose(_:)), "w"),
        ])
        let redo = item("ファイルの移動をやり直す", #selector(MainWindowController.redoMove(_:)), "Z")
        _ = menu("編集", [
            item("ファイルの移動を元に戻す", #selector(MainWindowController.undoMove(_:)), "z"),
            redo,
            .separator(),
            item("カット", #selector(NSText.cut(_:)), "x"),
            item("コピー", #selector(NSText.copy(_:)), "c"),
            item("ペースト", #selector(NSText.paste(_:)), "v"),
            item("すべて選択", #selector(NSText.selectAll(_:)), "a"),
        ])
        _ = menu("表示", [
            item("タイル表示/レンガ表示を切り替え", #selector(MainWindowController.toggleMosaic(_:)), "l"),
            .separator(),
            item("次の画像", #selector(ViewerWindowController.showNext(_:))),
            item("前の画像", #selector(ViewerWindowController.showPrevious(_:))),
            .separator(),
            item("拡大", #selector(ViewerWindowController.zoomIn(_:)), "+"),
            item("縮小", #selector(ViewerWindowController.zoomOut(_:)), "-"),
            item("拡大・縮小をリセット", #selector(ViewerWindowController.resetZoom(_:)), "0"),
            item("全体表示/実寸表示を切り替え", #selector(ViewerWindowController.toggleActualSize(_:))),
            .separator(),
            item("前後のサムネイルを表示/非表示", #selector(ViewerWindowController.toggleFilmstrip(_:)), "t"),
            item("ウィンドウを拡げる/戻す", #selector(ViewerWindowController.toggleExpanded(_:)), "e"),
            .separator(),
            item("フルスクリーン", #selector(NSWindow.toggleFullScreen(_:)), "f"),
        ])
        NSApp.windowsMenu = menu("ウインドウ", [
            item("サムネイルリストウィンドウを表示", #selector(showMain), "1", self),
            item("しまう", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        NSApp.mainMenu = bar
    }
}
