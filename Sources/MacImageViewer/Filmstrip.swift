import AppKit
import ViewerCore

/// 一枚絵ウィンドウの左端に、前後の画像を縦に並べる。
/// ふだんはいまの画像が中央に来る。ホイールで送ると、ほかの画像も見て選べる。
final class Filmstrip: NSView {
    static let width: CGFloat = 128
    /// クリックされた画像までの枚数(前なら負)
    var onPick: ((Int) -> Void)?

    private final class Cell {
        let layer = CALayer()
        var ticket: KeyedLoader<CGImage>.Ticket?
    }

    var files: [ImageFile]
    /// いまの画像の通し番号。最後から最初へつながるので、枚数を超えて増減する。
    private var slot: Int
    /// ホイールで中央からずらした量。正なら後ろの画像が見える。
    private var scrolled: CGFloat = 0
    private var cells: [Int: Cell] = [:]
    private let reel = CALayer()
    private let frameLayer = CALayer()
    private var side = 4
    private var cellHeight: CGFloat = 84

    init(files: [ImageFile], index: Int) {
        self.files = files
        slot = index
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
        layer?.masksToBounds = true
        layer?.addSublayer(reel)
        frameLayer.borderColor = NSColor.controlAccentColor.cgColor
        frameLayer.borderWidth = 3
        frameLayer.cornerRadius = 6
        frameLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.2).cgColor
        reel.addSublayer(frameLayer)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("前後の画像")
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 全部が一度に見えるほど少ないときは、送らず、同じ画像を二度並べない
    private var isShort: Bool { files.count <= side * 2 + 2 }
    private var centerSlot: Int { slot + Int((scrolled / cellHeight).rounded()) }

    private var visibleSlots: ClosedRange<Int> {
        isShort ? (slot - min(side, (files.count - 1) / 2))...(slot + min(side, files.count / 2))
            : (centerSlot - side)...(centerSlot + side)
    }

    private func index(of slot: Int) -> Int { ((slot % files.count) + files.count) % files.count }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize.height > 0 else { return }
        // 高さに合わせて、前後3〜5枚ずつにする
        side = min(max(Int(((newSize.height / 84 - 1) / 2).rounded()), 3), 5)
        let ratio = newSize.height / CGFloat(side * 2 + 1) / cellHeight
        cellHeight *= ratio
        scrolled = isShort ? 0 : scrolled * ratio
        withoutAnimation {
            for (slot, cell) in cells { layOut(cell, slot) }
            frameLayer.frame = highlightFrame
            reel.position = reelPosition
        }
        updateCells()
    }

    private var reelPosition: CGPoint { CGPoint(x: 0, y: bounds.midY + CGFloat(slot) * cellHeight + scrolled) }

    private var highlightFrame: CGRect {
        CGRect(x: 5, y: -(CGFloat(slot) + 0.5) * cellHeight + 2, width: bounds.width - 10, height: cellHeight - 4)
    }

    private func layOut(_ cell: Cell, _ slot: Int) {
        cell.layer.frame = CGRect(x: 12, y: -(CGFloat(slot) + 0.5) * cellHeight + 8, width: bounds.width - 24, height: cellHeight - 16)
        for sub in cell.layer.sublayers ?? [] {
            if let mark = sub as? PlayMark {
                mark.place(center: CGPoint(x: cell.layer.bounds.midX, y: cell.layer.bounds.midY), diameter: 26)
            } else {
                // 最後の画像と最初の画像の境目の線
                sub.frame = CGRect(x: 0, y: cell.layer.bounds.height + 7, width: cell.layer.bounds.width, height: 2)
            }
        }
    }

    private func withoutAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    func move(by delta: Int) {
        var from = reel.presentation()?.position ?? reel.position
        let highlightFrom = frameLayer.presentation()?.position ?? frameLayer.position
        slot += delta
        scrolled = 0
        withoutAnimation {
            reel.position = reelPosition
            frameLayer.frame = highlightFrame
        }
        updateCells()
        guard !isHidden else { return }
        // 遠くまで送っていたときは、画像のない所を長く流さない
        let limit = CGFloat(side + 2) * cellHeight
        from.y = min(max(from.y, reel.position.y - limit), reel.position.y + limit)
        for (layer, start) in [(reel, from), (frameLayer, highlightFrom)] {
            let slide = CABasicAnimation(keyPath: "position")
            slide.fromValue = start
            slide.duration = 0.22
            slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(slide, forKey: "slide")
        }
    }

    override func scrollWheel(with event: NSEvent) {
        scroll(by: -event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : cellHeight / 2))
    }

    func scroll(by amount: CGFloat) {
        guard !isShort, amount != 0 else { return }
        scrolled += amount
        reel.removeAnimation(forKey: "slide")
        frameLayer.removeAnimation(forKey: "slide")
        withoutAnimation { reel.position = reelPosition }
        updateCells()
    }

    private func updateCells() {
        guard bounds.height > 0, !isHidden else { return }
        withoutAnimation {
            let visible = visibleSlots
            // 動いている途中で空白が見えないよう、少し先まで用意して残す
            let ahead = isShort ? 0 : 2, keep = isShort ? 0 : 6
            for s in (visible.lowerBound - ahead)...(visible.upperBound + ahead) where cells[s] == nil { add(s) }
            for (s, cell) in cells where s < visible.lowerBound - keep || s > visible.upperBound + keep {
                if let ticket = cell.ticket { Library.thumbnails.cancel(ticket) }
                cell.layer.removeFromSuperlayer()
                cells[s] = nil
            }
            for (s, cell) in cells { cell.layer.opacity = s == slot ? 1 : 0.6 }
        }
    }

    private func add(_ s: Int) {
        let file = files[index(of: s)]
        let cell = Cell()
        cell.layer.contentsGravity = .resizeAspect
        cell.layer.minificationFilter = .trilinear
        if file.isVideo { cell.layer.addSublayer(PlayMark()) }
        if index(of: s) == 0 && !isShort {
            let line = CALayer()
            line.backgroundColor = NSColor(white: 0.75, alpha: 1).cgColor
            cell.layer.addSublayer(line)
        }
        layOut(cell, s)
        reel.addSublayer(cell.layer)
        cells[s] = cell
        cell.ticket = Library.thumbnails.request(file) { [weak self, weak cell] image in
            self?.withoutAnimation {
                cell?.layer.contents = image
                if image == nil { cell?.layer.backgroundColor = NSColor(white: 0.3, alpha: 1).cgColor }
            }
        }
    }

    func setShown(_ shown: Bool) {
        isHidden = !shown
        if shown {
            scrolled = 0
            withoutAnimation { reel.position = reelPosition }
            updateCells()
        } else {
            stop()
        }
    }

    /// 並ぶファイルが変わったとき、並べ直す
    func reset(files: [ImageFile], index: Int) {
        stop()
        self.files = files
        slot = index
        scrolled = 0
        reel.removeAnimation(forKey: "slide")
        frameLayer.removeAnimation(forKey: "slide")
        withoutAnimation {
            reel.position = reelPosition
            frameLayer.frame = highlightFrame
        }
        updateCells()
    }

    func stop() {
        for cell in cells.values {
            if let ticket = cell.ticket { Library.thumbnails.cancel(ticket) }
            cell.layer.removeFromSuperlayer()
        }
        cells = [:]
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { pick(at: convert(event.locationInWindow, from: nil).y) }

    func pick(at y: CGFloat) {
        let picked = Int(((reelPosition.y - y) / cellHeight).rounded())
        let isThere = isShort ? visibleSlots.contains(picked) : cells[picked] != nil
        if picked != slot, isThere { onPick?(picked - slot) }
    }

    /// 計測用:並んでいる画像の番号(上から)と、画像が出ている数
    var shownIndexes: [Int] { visibleSlots.map(index(of:)) }
    var loadedCount: Int { visibleSlots.filter { cells[$0]?.layer.contents != nil }.count }
    var rowHeight: CGFloat { cellHeight }
}
