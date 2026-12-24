import AppKit
import ViewerCore

/// 開発用:実際の画面を自動操作して、動きと速さを確かめる。
/// --stay を付けると、計測せずにフォルダを開いたままにする。
/// 使い方: MacImageViewer --measure <フォルダ> --cache <一時保存先>
enum DevHarness {
    static var isRequested: Bool { CommandLine.arguments.contains("--measure") }

    static var cacheBase: URL? {
        guard isRequested, let i = CommandLine.arguments.firstIndex(of: "--cache") else { return nil }
        return URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
    }

    static func run(_ main: MainWindowController) {
        let folder = URL(fileURLWithPath: CommandLine.arguments[CommandLine.arguments.firstIndex(of: "--measure")! + 1])
        if CommandLine.arguments.contains("--stay") {
            // ふだんの起動と同じ道筋で、前回のフォルダとして開く
            Settings.lastFolder = folder
            main.openInitialFolder()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                // 最初のファイル3つを、最初のフォルダへ落とす
                if CommandLine.arguments.contains("--drop") {
                    main.grid.beginDrag((0..<3).map { $0 + main.grid.folders.count })
                    say("ドロップ: \(main.grid.simulateDrop(FakeDrag(main.grid.itemCenter(0))))")
                    FileDrag.files = []
                }
                say("ツリーで選ばれているフォルダ: \(main.tree.selectedPath ?? "なし")")
            }
            return
        }
        if CommandLine.arguments.contains("--tiles") {
            Task { @MainActor in
                await measureTiles(main, folder)
                NSApp.terminate(nil)
            }
            return
        }
        Task { @MainActor in
            await measure(main, folder)
            NSApp.terminate(nil)
        }
    }

    private static func say(_ s: String) { print(s); fflush(stdout) }

    /// 直前に待ったあと、画面に渡すのにかかった時間
    @MainActor private static var lastFlush = 0.0

    @MainActor private static func wait(_ limit: Double = 20, _ done: () -> Bool) async -> Double {
        let start = CACurrentMediaTime()
        while !done() && CACurrentMediaTime() - start < limit { try? await Task.sleep(for: .milliseconds(2)) }
        let drawn = CACurrentMediaTime()
        CATransaction.flush()
        lastFlush = (CACurrentMediaTime() - drawn) * 1000
        return (CACurrentMediaTime() - start) * 1000
    }

    /// 動画の再生・シーク・コマ送りを確かめる
    @MainActor private static func checkVideo(_ main: MainWindowController) async {
        guard let i = main.grid.files.firstIndex(where: \.isVideo) else { return }
        main.openViewer(at: i)
        guard let viewer = main.latestViewer else { return }
        let video = viewer.video
        video.player.isMuted = true
        let ready = await wait(10) { viewer.canvas.isVideoVisible }
        say("動画「\(main.grid.files[i].name)」: 最初のコマまで \(String(format: "%.0f ms", ready))、長さ \(video.duration)秒")
        let t0 = video.currentTime
        try? await Task.sleep(for: .milliseconds(1000))
        say(String(format: "再生 %d: 1秒で %.2f秒進んだ", video.isPlaying ? 1 : 0, video.currentTime - t0))
        video.togglePlay()
        try? await Task.sleep(for: .milliseconds(200))
        var times = [video.currentTime]
        for n in [1, 1, 1, -1, -1] {
            if n > 0 { video.stepForward() } else { video.stepBack() }
            try? await Task.sleep(for: .milliseconds(150))
            times.append(video.currentTime)
        }
        say("コマ送り+3・コマ戻し-2(コマ数): " + zip(times.dropFirst(), times).map { String(format: "%+.2f", ($0 - $1) * 30) }.joined(separator: " "))
        video.beginScrub()
        for n in 0..<60 {
            video.scrub(to: video.duration * Double(n) / 80)
            try? await Task.sleep(for: .milliseconds(16))
        }
        let lag = await wait(3) { abs(video.currentTime - video.duration * 59 / 80) < 0.15 }
        say("シークバーのドラッグ1秒: 止めてから \(String(format: "%.0f ms", lag)) で追いついた")
        video.endScrub()
        let area = viewer.canvas.convert(viewer.canvas.viewport.rect, to: nil), bar = video.bar.convert(video.bar.bounds, to: nil)
        say("操作の列が動画に重なる: \(area.intersects(bar))")
        viewer.close()
    }

    /// ドラッグの代わりに、受け取る側へ渡す情報
    private final class FakeDrag: NSObject, NSDraggingInfo {
        var draggingLocation: NSPoint
        init(_ p: NSPoint) { draggingLocation = p }
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { .move }
        var draggedImageLocation: NSPoint { draggingLocation }
        var draggedImage: NSImage? { nil }
        var draggingPasteboard: NSPasteboard { NSPasteboard(name: .drag) }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 0 }
        var draggingFormation = NSDraggingFormation.default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to p: NSPoint) {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        func resetSpringLoading() {}
    }

    /// 一時保存先の中に作った写しだけを使って、移動・同名・取り消しを確かめる
    @MainActor private static func checkMoves(_ main: MainWindowController, _ source: URL) async {
        let fm = FileManager.default
        guard let cache = cacheBase else { return }
        let room = cache.appendingPathComponent("移動の確認-\(UUID().uuidString)").resolvingSymlinksInPath()
        let sub = room.appendingPathComponent("行き先")
        try! fm.createDirectory(at: sub, withIntermediateDirectories: true)
        let originals = main.grid.files.filter { !$0.isVideo }.prefix(3)
        let originalMovie = main.grid.files.first(where: \.isVideo)
        guard originals.count == 3 else { return }
        for (i, f) in originals.enumerated() { try! fm.copyItem(at: f.url, to: room.appendingPathComponent("\(i + 1).jpg")) }
        try! fm.copyItem(at: originals[0].url, to: sub.appendingPathComponent("3.jpg"))
        func names(_ u: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        func state() -> String { "元 \(names(room)) 行き先 \(names(sub))" }
        main.go(to: room)
        _ = await wait(5) { main.grid.files.count == 3 }
        Flags.toggle(2, [main.grid.files[0]])
        main.openViewer(at: 0)

        // 一覧のフォルダへ、2枚まとめて(1枚は同じ名前がある)
        func drop(_ items: [Int]) -> Bool {
            main.grid.beginDrag(items)
            defer { FileDrag.files = [] }
            return main.grid.simulateDrop(FakeDrag(main.grid.itemCenter(0)))
        }
        say("ドロップ(1と3): \(drop([1, 3]))")
        _ = await wait(3) { main.window!.attachedSheet != nil }
        let sheet = main.window!.attachedSheet
        func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
        let all = sheet?.contentView.map(buttons)?.filter { !$0.title.isEmpty } ?? []
        say("同じ名前の確認: \(all.map(\.title))")
        all.first { $0.title == "名前を変えて移動" }?.performClick(nil)
        _ = await wait(5) { !main.moves.isBusy && main.grid.files.count == 1 }
        say("移動後: \(state())「\(main.moves.hudText)」")
        say("移動後のフラグ: 行き先 \(Flags.store.flags(of: sub.appendingPathComponent("1.jpg").path))、一枚絵ウィンドウ \(main.latestViewer!.shownFlags)")
        main.undoMove(nil)
        _ = await wait(5) { !main.moves.isBusy && main.grid.files.count == 3 }
        say("元に戻す: \(state()) フラグ \(Flags.store.flags(of: room.appendingPathComponent("1.jpg").path))「\(main.moves.hudText)」")
        main.redoMove(nil)
        _ = await wait(5) { !main.moves.isBusy && main.grid.files.count == 1 }
        say("やり直す: \(state())")
        main.undoMove(nil)
        _ = await wait(5) { !main.moves.isBusy && main.grid.files.count == 3 }
        main.latestViewer?.close()

        // ツリーのフォルダへ(ツリーに出る場所にあるときだけ)
        main.tree.expandSelected()
        _ = await wait(3) { main.tree.rowCenter("行き先") != nil }
        main.grid.beginDrag([2])
        if let row = main.tree.rowCenter("行き先") {
            let drag = FakeDrag(row), tree = main.tree.dropTarget
            let ok = main.tree.outlineView(tree, validateDrop: drag, proposedItem: nil, proposedChildIndex: 0)
            let node = tree.item(atRow: tree.row(at: tree.convert(row, from: nil)))
            say("ツリーへドロップ: \(ok == .move) \(main.tree.outlineView(tree, acceptDrop: drag, item: node, childIndex: -1))")
            _ = await wait(5) { !main.moves.isBusy && main.grid.files.count == 2 }
            say("移動後: \(state())")
        } else {
            say("ツリーに「行き先」が見えていないので、ツリーへの移動は未確認")
        }
        say("同じフォルダへは受け取らない: \(!FileDrag.accepts(room))")
        FileDrag.files = []

        // アプリの外で中身が変わったフォルダのタイル
        _ = await wait(5) { FolderPreviews.shared.isIdle && main.grid.isVisiblePartReady }
        let before = main.grid.tileCount(0)
        for (title, change) in [("1枚消した", { try! fm.removeItem(at: sub.appendingPathComponent("3.jpg")) }),
                                ("2枚足した", { for n in ["a.jpg", "b.jpg"] { try! fm.copyItem(at: originals[1].url, to: sub.appendingPathComponent(n)) } })] as [(String, () -> Void)] {
            main.goBack(nil)
            try? await Task.sleep(for: .milliseconds(300))
            change()
            main.goForward(nil)
            _ = await wait(5) { main.grid.folders.count == 1 && main.grid.tileProgress.known == 1 }
            let shown = main.grid.tileCount(0)
            _ = await wait(5) { FolderPreviews.shared.isIdle && main.grid.tileProgress.ready == 1 }
            say("タイル(\(title)): 前 \(before)枚 → すぐ出た \(shown)枚 → 確認後 \(main.grid.tileCount(0))枚")
        }

        // 削除。ゴミ箱は代わりのフォルダを使い、本物には入れない。
        let bin = room.appendingPathComponent("ゴミ箱の代わり"), many = room.appendingPathComponent("削除")
        for u in [bin, many] { try! fm.createDirectory(at: u, withIntermediateDirectories: true) }
        for i in 1...6 { try! fm.copyItem(at: originals[i % 3].url, to: many.appendingPathComponent("\(i).jpg")) }
        main.moves.trash = { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }
        defer { main.moves.trash = FileTrash.systemTrash }
        main.go(to: many)
        _ = await wait(5) { main.grid.files.count == 6 }
        Flags.toggle(1, [main.grid.files[1]])
        /// 出てきた確認の文を書き出し、ボタンを押す
        func answer(_ window: NSWindow?, _ title: String) async {
            _ = await wait(3) { window?.attachedSheet != nil }
            guard let view = window?.attachedSheet?.contentView else { say("確認が出ていない"); return }
            func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
            let found = buttons(view).filter { !$0.title.isEmpty }
            say("  確認: \(texts(view)) \(found.map(\.title)) Returnで進むボタン: \(found.first { $0.keyEquivalent == "\r" }?.title ?? "なし")")
            // 画面を絵に残す(SNAP に保存先を指定したときだけ)
            if let folder = ProcessInfo.processInfo.environment["SNAP"], let parent = window?.contentView?.superview {
                for (n, v) in [("確認", view), ("ウィンドウ", parent)] {
                    guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(n)-\(title)-\(window === main.window ? "一覧" : "画像").png"))
                }
            }
            found.first { $0.title == title }?.performClick(nil)
            _ = await wait(3) { window?.attachedSheet == nil }
        }
        func settle(_ count: Int) async {
            _ = await wait(5) { !main.moves.isBusy && main.grid.files.count == count }
        }
        main.grid.select([0, 1])
        say("右クリックのメニューの最後: \(main.grid.menuAt(1)?.items.last?.title ?? "")")
        main.deleteFiles(nil)
        await answer(main.window, "キャンセル")
        say("キャンセル: \(names(many))")
        main.openViewer(at: 0)
        main.openViewer(at: 2)
        let watching = main.latestViewer!
        main.deleteFiles(nil)
        await answer(main.window, "ゴミ箱に入れる")
        await settle(4)
        say("2個を削除: 残り \(names(many)) ゴミ箱 \(names(bin))「\(main.moves.hudText)」フラグ \(Flags.store.flags(of: many.appendingPathComponent("2.jpg").path))")
        say("開いていた一枚絵ウィンドウ: \(watching.window!.title) \(watching.index + 1)枚目(変わらない)")
        watching.move(3)
        watching.deleteFiles(nil)
        await answer(watching.window, "ゴミ箱に入れる")
        await settle(3)
        say("一枚絵ウィンドウで最後を削除: → \(watching.window!.title)「\(watching.noticeText ?? "")」並び \(watching.strip.shownIndexes)")
        if let movie = originalMovie {
            // 再生中の動画を削除。1回目は失敗させて、開き直すことも確かめる。
            try! fm.copyItem(at: movie.url, to: many.appendingPathComponent("0.mp4"))
            main.reloadFolder(nil)
            await settle(4)
            main.openViewer(at: 0)
            let player = main.latestViewer!
            _ = await wait(5) { player.isFullShown }
            player.video.togglePlay()
            let bin = main.moves.trash
            main.moves.trash = { _ in throw CocoaError(.fileWriteNoPermission) }
            player.deleteFiles(nil)
            await answer(player.window, "ゴミ箱に入れる")
            await answer(player.window, "OK")
            let isBack = await wait(5) { player.isFullShown && player.video.duration > 0 }
            say("動画の削除に失敗: \(player.window!.title) を開き直した \(isBack) 残り \(names(many))")
            main.moves.trash = bin
            player.deleteFiles(nil)
            await answer(player.window, "ゴミ箱に入れる")
            await settle(3)
            say("動画を削除: → \(player.window!.title) 残り \(names(many))")
            // いちばん狭くしたとき、上の列のボタンが重ならないか
            player.window!.setFrame(NSRect(x: 100, y: 100, width: 960, height: 420), display: true)
            Flags.store.toggle(0, paths: [main.grid.files[0].flagPath])
            Flags.store.toggle(1, paths: [main.grid.files[0].flagPath])
            try? await Task.sleep(for: .milliseconds(200))
            let bar = player.window!.contentView!.subviews.compactMap { $0 as? NSStackView }.first!
            let frames = bar.views.filter { !$0.isHidden }.map { $0.alignmentRect(forFrame: $0.frame) }
            say("狭いときのボタン: 間隔 \(zip(frames, frames.dropFirst()).map { Int(($1.minX - $0.maxX).rounded()) }) はみ出し \(frames.last!.maxX > bar.bounds.width) 幅 \(player.window!.frame.width) 隠れたもの \(bar.views.count - frames.count)")
            player.close()
        }
        main.moves.trash = { _ in throw CocoaError(.featureUnsupported) }
        watching.deleteFiles(nil)
        await answer(watching.window, "ゴミ箱に入れる")
        await answer(watching.window, "完全に削除")
        await settle(2)
        say("ゴミ箱が使えない場所: → \(watching.window!.title) 残り \(names(many))「\(main.moves.hudText)」")
        let remote = main.grid.files.map { ImageFile(url: $0.url, modified: $0.modified, size: $0.size, isRemote: true, flagPath: $0.flagPath) }
        main.moves.delete(remote, in: main.window)
        await answer(main.window, "削除")
        await settle(0)
        say("NASの扱いで全部: 残り \(names(many))「\(main.moves.hudText)」一枚絵ウィンドウは閉じた: \(watching.window?.isVisible == false)")
        main.goBack(nil)

        main.goBack(nil)
        _ = await wait(5) { main.grid.files.count > 3 && main.grid.isVisiblePartReady }
        try? fm.removeItem(at: room)
    }

    /// フォルダの中の画像のタイルが出そろうまでの時間。読み取りしかしない。
    @MainActor private static func measureTiles(_ main: MainWindowController, _ folder: URL) async {
        for title in ["起動して最初", "ほかの場所から戻ったとき", "もう一度戻ったとき"] {
            main.open(URL(fileURLWithPath: "/private/tmp"))
            try? await Task.sleep(for: .milliseconds(700))
            let start = CACurrentMediaTime()
            main.open(folder)
            let list = await wait(60) { !main.grid.folders.isEmpty }
            var first = 0.0, known = 0.0
            _ = await wait(120) {
                let p = main.grid.tileProgress
                if p.ready > 0 && first == 0 { first = (CACurrentMediaTime() - start) * 1000 }
                if p.folders > 0 && p.known == p.folders && known == 0 { known = (CACurrentMediaTime() - start) * 1000 }
                return p.folders > 0 && p.ready == p.folders
            }
            let p = main.grid.tileProgress
            say(String(format: "%@: 一覧まで %.0f ms、最初のタイル %.0f ms、中の画像が分かるまで %.0f ms、見えている%d個すべて %.0f ms", title, list, first, known,
                       p.folders, (CACurrentMediaTime() - start) * 1000))
            say(String(format: "  うち画面に渡す時間 %.0f ms", lastFlush))
            let settled = await wait(60) { FolderPreviews.shared.isIdle }
            say(String(format: "  変わっていないかの確認が終わるまで、さらに %.0f ms", settled))
        }
    }

    @MainActor private static func measure(_ main: MainWindowController, _ folder: URL) async {
        func ms(_ v: Double) -> String { String(format: "%.0f ms", v) }
        main.open(folder)
        let first = await wait { main.grid.isVisiblePartReady }
        say("一覧(最初の\(main.grid.visibleCount)枚が出そろうまで): \(ms(first))  全\(main.grid.files.count)枚")
        guard !main.grid.files.isEmpty else { return }

        let start = CACurrentMediaTime()
        main.openViewer(at: 0)
        guard let viewer = main.latestViewer else { return }
        let opened = (CACurrentMediaTime() - start) * 1000
        let full = await wait { viewer.isFullShown }
        say("大きな表示: ウィンドウ \(ms(opened))、元画像まで \(ms(opened + full))")
        say("画面 \(viewer.window!.screen!.visibleFrame.size) ウィンドウ \(viewer.window!.frame.size) 画像 \(viewer.canvas.viewport.rect)")

        var normal: [Double] = []
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(500))
            let t = CACurrentMediaTime()
            viewer.move(1)
            _ = await wait { viewer.isFullShown }
            normal.append((CACurrentMediaTime() - t) * 1000)
        }
        say("次へ(0.5秒おき・元画像まで): 最大 \(ms(normal.max()!))")

        var fast: [Double] = []
        for _ in 0..<40 {
            let t = CACurrentMediaTime()
            viewer.move(1)
            CATransaction.flush()
            fast.append((CACurrentMediaTime() - t) * 1000)
            try? await Task.sleep(for: .milliseconds(100))
        }
        let settle = await wait { viewer.isFullShown }
        say("次へ(押しっぱなし・操作1回の処理): 最大 \(ms(fast.max()!))、止めてから元画像まで \(ms(settle))")

        while viewer.index != 0 { viewer.move(-1) }
        viewer.move(-1)
        say("先頭で前へ → \(viewer.index + 1)枚目「\(viewer.noticeText ?? "")」")
        viewer.move(1)
        say("末尾で次へ → \(viewer.index + 1)枚目「\(viewer.noticeText ?? "")」")
        _ = await wait { viewer.isFullShown }

        // 本物と同じ信号をウィンドウに渡す
        let canvas = viewer.canvas
        let local = CGPoint(x: canvas.bounds.width * 0.55, y: canvas.bounds.height * 0.6)
        func wheel(_ amount: Int32) {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: amount, wheel2: 0, wheel3: 0)!
            let onScreen = viewer.window!.convertPoint(toScreen: canvas.convert(local, to: nil))
            event.location = CGPoint(x: onScreen.x, y: NSScreen.screens[0].frame.height - onScreen.y)
            if let e = NSEvent(cgEvent: event) { canvas.scrollWheel(with: e) }
            CATransaction.flush()
        }
        func mouse(_ type: NSEvent.EventType, _ offset: CGFloat = 0, count: Int = 1) {
            let p = canvas.convert(local, to: nil)
            let e = NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x + offset, y: p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: viewer.window!.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: e)
            case .leftMouseUp: canvas.mouseUp(with: e)
            default: canvas.mouseDragged(with: e)
            }
        }
        let index0 = viewer.index, before = canvas.viewport
        var seen: [Int] = []
        for n in [-1, -1, 1, 1] as [Int32] { wheel(n); seen.append(viewer.index - index0) }
        say("ホイール(下・下・上・上): 位置 \(seen)、倍率は変わらない \(canvas.viewport.mode == .fit)")
        _ = await wait { viewer.isFullShown }
        mouse(.leftMouseDown)
        for _ in 0..<10 { wheel(1) }
        let zoomed = canvas.viewport
        mouse(.leftMouseDragged, 3)
        let trembled = canvas.viewport.rect == zoomed.rect
        mouse(.leftMouseDragged, 30)
        mouse(.leftMouseUp)
        mouse(.leftMouseDown, count: 2)
        mouse(.leftMouseUp, count: 2)
        say("左を押しながらホイール10回: 倍率 \(String(format: "%.3f → %.3f", before.scale, zoomed.scale))、\(viewer.index == index0 ? "同じ画像のまま" : "画像が変わった")、手ぶれで動かない \(trembled)、直後の押し直しで倍率が戻らない \(canvas.viewport.scale == zoomed.scale)")
        mouse(.leftMouseDown, count: 2)
        mouse(.leftMouseUp, count: 2)
        say("ふつうのダブルクリックで全体表示: \(canvas.viewport.mode == .fit)")
        viewer.helpButton.showHelp()
        say("「?」の説明: \(viewer.helpButton.helpWindow?.isVisible == true) \(viewer.helpButton.accessibilityHelp() ?? "")")
        viewer.helpButton.hideHelp()
        canvas.toggleActualSize()
        canvas.toggleActualSize()
        say("全体表示に戻る: \(canvas.viewport.rect == before.rect)")
        // 本物のマウスの位置に左右されないよう、位置を直接渡す
        let h = canvas.bounds.midY, w = canvas.bounds.width
        for (name, x) in [("中央", w / 2), ("右端の近く", w - 150), ("少し離れた所", w - 250), ("十分離れた所", w - 400), ("左端の近く", 100)] {
            viewer.updateArrows(mouse: CGPoint(x: x, y: h))
            try? await Task.sleep(for: .milliseconds(700))
            say("左右ボタン(マウスが\(name)): 左 \(viewer.arrowVisibility[0]) 右 \(viewer.arrowVisibility[1])")
        }
        let normal0 = viewer.window!.frame
        viewer.toggleExpanded(nil)
        try? await Task.sleep(for: .milliseconds(800))
        say("拡げるボタン: \(normal0.size) → \(viewer.window!.frame.size)")
        viewer.toggleExpanded(nil)
        try? await Task.sleep(for: .milliseconds(800))
        say("元に戻す: \(viewer.window!.frame == normal0)")
        let s0 = canvas.viewport.scale
        viewer.zoomIn(nil); viewer.zoomIn(nil)
        let s1 = canvas.viewport.scale
        viewer.zoomOut(nil)
        let s2 = canvas.viewport.scale
        viewer.resetZoom(nil)
        say(String(format: "拡大×2・縮小・リセット: %.3f → %.3f → %.3f → %.3f", s0, s1, s2, canvas.viewport.scale))
        _ = await wait(3) { viewer.strip.loadedCount == viewer.strip.shownIndexes.count }
        say("左端のサムネイル(\(viewer.index + 1)枚目を表示中): \(viewer.strip.shownIndexes.map { $0 + 1 }) 画像あり \(viewer.strip.loadedCount)")
        let row = viewer.strip.rowHeight
        viewer.strip.scroll(by: row * 20)
        _ = await wait(3) { viewer.strip.loadedCount == viewer.strip.shownIndexes.count }
        say("サムネイルを20枚分スクロール: \(viewer.strip.shownIndexes.map { $0 + 1 }) 画像あり \(viewer.strip.loadedCount)、表示中は\(viewer.index + 1)枚目のまま")
        viewer.strip.pick(at: viewer.strip.bounds.midY - row)
        try? await Task.sleep(for: .milliseconds(400))
        say("スクロール先をクリック: \(viewer.index + 1)枚目へ、並びは \(viewer.strip.shownIndexes.map { $0 + 1 })")
        let width = canvas.bounds.width
        viewer.toggleFilmstrip(nil)
        viewer.window!.contentView!.layoutSubtreeIfNeeded()
        let wide = canvas.bounds.width
        viewer.toggleFilmstrip(nil)
        viewer.window!.contentView!.layoutSubtreeIfNeeded()
        say("サムネイルの非表示・再表示: 画像の幅 \(width) → \(wide) → \(canvas.bounds.width)")
        main.openViewer(at: 3)
        say("2枚目のウィンドウの位置のずれ: \(main.latestViewer!.window!.frame.minX - viewer.window!.frame.minX)")
        main.latestViewer?.close()
        viewer.close()

        await checkVideo(main)

        // クリックの信号をウィンドウに渡し、履歴とフォルダでの移動を確かめる
        func click(_ point: CGPoint, count: Int = 1) async {
            for n in 1...count {
                let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap {
                    NSEvent.mouseEvent(with: $0, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: main.window!.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)
                }
                NSApp.postEvent(events[1], atStart: false)
                main.window!.sendEvent(events[0])
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
        // フラグ
        let head = main.grid.folders.count
        main.grid.select([head, head + 1])
        Flags.toggle(0, main.grid.selectedFiles)
        main.grid.select([head])
        Flags.toggle(4, main.grid.selectedFiles)
        main.openViewer(at: 0)
        say("フラグ: 1枚目の印 \(main.grid.shownFlags(head))、2枚目 \(main.grid.shownFlags(head + 1))、一枚絵ウィンドウ \(main.latestViewer!.shownFlags)、件数 \(Flags.store.counts)")
        main.latestViewer?.close()
        main.tree.flags.setExpanded(true, animated: false)
        main.window!.contentView!.layoutSubtreeIfNeeded()
        await click(main.tree.flags.rowCenter(0))
        say("フラグの一覧: 「\(main.window!.title)」 \(main.grid.files.map(\.name))")
        main.goBack(nil)
        _ = await wait(3) { main.grid.files.count > 2 }
        say("戻る: \(main.folder?.path == folder.path)")
        main.tree.flags.setExpanded(false, animated: false)

        // 右クリックのメニュー
        func titles(_ m: NSMenu?) -> String { m?.items.map { ($0.state == .on ? "✓" : "") + $0.title }.joined(separator: " ") ?? "なし" }
        let fileMenu = main.grid.menuAt(head + 1)
        say("ファイルのメニュー: " + titles(fileMenu))
        fileMenu?.performActionForItem(at: 4)
        say("メニューで4番目を選んだあとの2枚目: \(main.grid.shownFlags(head + 1))")
        if head > 0 {
            let n = Settings.favorites.count
            let folderMenu = main.grid.menuAt(0)
            folderMenu?.performActionForItem(at: 1)
            say("フォルダのメニュー: \(titles(folderMenu))、お気に入り \(n) → \(Settings.favorites.count)件")
            Settings.favorites.removeLast()
        }
        main.tree.flags.menu(9)?.performActionForItem(at: 0)
        let sheet = await wait(3) { main.window!.attachedSheet != nil }
        func find<T: NSView>(_ v: NSView, _ type: T.Type, _ ok: (T) -> Bool) -> T? {
            if let t = v as? T, ok(t) { return t }
            return v.subviews.compactMap { find($0, type, ok) }.first
        }
        if let root = main.window!.attachedSheet?.contentView {
            find(root, NSTextField.self) { $0.isEditable }?.stringValue = "あとで見る"
            find(root, NSButton.self) { $0.title == "変更" }?.performClick(nil)
        }
        _ = await wait(3) { main.window!.attachedSheet == nil }
        say("フラグの名前を変える(\(ms(sheet))): \(Flags.store.label(9))")

        // 小さいウィンドウで、3つの一覧を全部開く
        let lists = [main.tree.favorites, main.tree.flags, main.tree.history]
        let size = main.window!.frame.size
        lists.forEach { $0.setExpanded(true, animated: false) }
        main.window!.setContentSize(main.window!.contentMinSize == .zero ? main.window!.minSize : main.window!.contentMinSize)
        try? await Task.sleep(for: .milliseconds(200))
        say("最小のウィンドウ \(main.window!.frame.size): 一覧の高さ \(lists.map { Int($0.view.frame.height) })、ツリー \(Int(main.tree.treeHeight))")
        lists.forEach { $0.setExpanded(false, animated: false) }
        main.window!.setFrame(NSRect(origin: main.window!.frame.origin, size: size), display: true)

        await checkMoves(main, folder)

        // レンガ表示
        let m = CACurrentMediaTime()
        main.toggleMosaic(nil)
        _ = await wait(20) { main.grid.itemCount == main.grid.folders.count + main.grid.files.count && main.grid.isVisiblePartReady }
        let frames = (0..<main.grid.itemCount).map(main.grid.frame)
        let covered = frames.reduce(0) { $0 + ($1.width + 1) * ($1.height + 1) }
        let area = (main.grid.width + 1) * ((frames.last?.maxY ?? 0) + 1)
        say("レンガ表示: フォルダ\(main.grid.folders.count)個と合わせて\(frames.count)個、出そろうまで \(ms((CACurrentMediaTime() - m) * 1000))、1の線以外のすき間 \(area - covered)、見えている \(main.grid.visibleCount)枚")
        main.toggleMosaic(nil)
        try? await Task.sleep(for: .milliseconds(300))

        if let sub = main.grid.folders.first {
            _ = await wait(3) { main.grid.tileCount(0) == 4 }
            say("フォルダの中の画像のタイル: \(main.grid.folders.indices.prefix(3).map { main.grid.tileCount($0) })")
            await click(main.grid.itemCenter(0), count: 2)
            say("フォルダをダブルクリック: \(main.folder?.path == sub.path)")
            main.goBack(nil)
            try? await Task.sleep(for: .milliseconds(400))
            let back = main.folder?.path == folder.path
            main.goForward(nil)
            try? await Task.sleep(for: .milliseconds(400))
            say("戻る・進む: \(back) \(main.folder?.path == sub.path)")
            main.tree.history.setExpanded(true, animated: false)
            main.window!.contentView!.layoutSubtreeIfNeeded()
            await click(main.tree.history.rowCenter(1))
            say("履歴の2番目をクリック: \(main.folder?.path == folder.path)")
        }
        say("閉じたあとのウィンドウ数: \(main.latestViewer == nil ? 0 : 1)")
    }
}
