import AppKit
import AVFoundation
import ViewerCore

/// 画像を1枚描く場所。拡大・縮小は、描き直さずに画像の置き場所だけを動かす。
final class ImageCanvas: NSView {
    var onStep: ((Int) -> Void)?
    var onModeChange: ((Viewport.Mode) -> Void)?
    /// マウスの位置。画像の外に出たら nil。
    /// 動画のときのキー操作。処理したら true を返す。
    var onKey: ((NSEvent) -> Bool)?
    var onMouse: ((CGPoint?) -> Void)?
    private(set) var viewport = Viewport()
    private let imageLayer = CALayer()
    private let videoLayer = AVPlayerLayer()
    private var videoReady: NSKeyValueObservation?
    private var animationID = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        layer?.masksToBounds = true
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .linear
        imageLayer.contentsGravity = .resize
        layer?.addSublayer(imageLayer)
        videoLayer.videoGravity = .resize
        layer?.addSublayer(videoLayer)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func naturalSize(_ pixels: CGSize) -> CGSize {
        let s = window?.backingScaleFactor ?? 2
        return CGSize(width: pixels.width / s, height: pixels.height / s)
    }

    /// 仮の縮小画像。本来の画像が届くまでの間だけ見せる。
    func showPlaceholder(_ image: CGImage?) {
        hideVideo()
        animationID += 1
        setContents(image)
        viewport.setNewImage(naturalSize: image.map { naturalSize(CGSize(width: $0.width, height: $0.height)) } ?? .zero)
        apply()
        onModeChange?(viewport.mode)
    }

    /// 動画も画像と同じ置き方をするので、拡大・縮小もできる
    func showVideo(_ player: AVPlayer, pixelSize: CGSize) {
        videoLayer.player = player
        if viewport.naturalSize == .zero {
            viewport.setNewImage(naturalSize: naturalSize(pixelSize))
        } else {
            viewport.refine(naturalSize: naturalSize(pixelSize))
        }
        apply()
        onModeChange?(viewport.mode)
        // 最初のコマが出るまでは、縮小画像を見せておく
        videoReady = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async {
                guard let self, self.videoReady != nil else { return }
                self.setContents(nil)
            }
        }
    }

    var isVideoVisible: Bool { videoLayer.player != nil && videoLayer.isReadyForDisplay }

    private func hideVideo() {
        videoReady = nil
        videoLayer.player = nil
    }

    func showFull(_ full: FullImage, replacingPlaceholder: Bool) {
        hideVideo()
        animationID += 1
        setContents(full.image)
        if replacingPlaceholder {
            viewport.refine(naturalSize: naturalSize(full.pixelSize))
        } else {
            viewport.setNewImage(naturalSize: naturalSize(full.pixelSize))
        }
        apply()
        onModeChange?(viewport.mode)
        if let data = full.animationData { animate(data) }
    }

    func stopAnimation() { animationID += 1 }

    private func animate(_ data: Data) {
        let id = animationID
        CGAnimateImageDataWithBlock(data as CFData, nil) { [weak self] _, frame, stop in
            guard let self, self.animationID == id else { stop.pointee = true; return }
            self.setContents(frame)
        }
    }

    private func setContents(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image
        CATransaction.commit()
    }

    private func apply() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = viewport.rect
        videoLayer.frame = viewport.rect
        CATransaction.commit()
    }

    private func change(_ body: (inout Viewport) -> Void) {
        let before = viewport.mode
        body(&viewport)
        apply()
        if viewport.mode != before { onModeChange?(viewport.mode) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        viewport.resize(newSize)
        apply()
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    func toggleActualSize(at point: CGPoint? = nil) {
        change { $0.toggleFitActual(at: point ?? CGPoint(x: bounds.midX, y: bounds.midY)) }
    }

    /// ボタンからの拡大・縮小。画面の中央を中心にする。
    func zoom(by factor: CGFloat) {
        change { $0.zoom(by: factor, at: CGPoint(x: bounds.midX, y: bounds.midY)) }
    }

    func resetZoom() { change { $0.fit() } }

    override func scrollWheel(with event: NSEvent) {
        // 指を離したあとの惰性では拡大し続けない
        guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return }
        // 「ナチュラルなスクロール」の設定によらず、ホイールを奥へ回すと拡大
        let away = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        let amount = event.hasPreciseScrollingDeltas ? away * 0.008 : min(max(away, -4), 4) * 0.15
        change { $0.zoom(by: exp(amount), at: point(event)) }
    }

    override func magnify(with event: NSEvent) {
        change { $0.zoom(by: max(0.2, 1 + event.magnification), at: point(event)) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 { toggleActualSize(at: point(event)) }
    }

    override func mouseDragged(with event: NSEvent) {
        NSCursor.closedHand.set()
        change { $0.pan(dx: event.deltaX, dy: -event.deltaY) }
        onMouse?(point(event))
    }

    override func mouseUp(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseMoved(with event: NSEvent) { onMouse?(point(event)) }
    override func mouseEntered(with event: NSEvent) { onMouse?(point(event)) }
    override func mouseExited(with event: NSEvent) { onMouse?(nil) }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        switch event.keyCode {
        case 123: onStep?(-1)
        case 124: onStep?(1)
        case 49: if !event.isARepeat { toggleActualSize() }
        case 53: window?.performClose(nil)
        default: super.keyDown(with: event)
        }
    }
}
