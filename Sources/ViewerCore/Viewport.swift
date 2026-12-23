import CoreGraphics

/// 画像をウィンドウのどこに、どの大きさで置くかの計算。縦横比は常に保つ。
public struct Viewport {
    public enum Mode { case fit, actual, free }
    public private(set) var mode = Mode.fit
    public private(set) var rect = CGRect.zero
    public private(set) var viewSize = CGSize.zero
    /// 実寸(画像の1画素=画面の1画素)で置いたときの大きさ
    public private(set) var naturalSize = CGSize.zero

    public init() {}

    public var scale: CGFloat { naturalSize.width > 0 ? rect.width / naturalSize.width : 1 }

    public var fitScale: CGFloat {
        guard naturalSize.width > 0, naturalSize.height > 0 else { return 1 }
        return min(viewSize.width / naturalSize.width, viewSize.height / naturalSize.height)
    }
    private var minScale: CGFloat { min(fitScale, 1) * 0.2 }
    private var maxScale: CGFloat { max(fitScale * 8, 16) }

    /// 次の画像に切り替える。全体表示に戻る。
    public mutating func setNewImage(naturalSize: CGSize) {
        self.naturalSize = naturalSize
        fit()
    }

    /// 仮の縮小画像を本来の画像に差し替える。見えている位置は変えない。
    public mutating func refine(naturalSize: CGSize) {
        self.naturalSize = naturalSize
        switch mode {
        case .fit: fit()
        case .actual: showActual(at: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2))
        case .free: break
        }
    }

    public mutating func resize(_ size: CGSize) {
        let old = viewSize
        viewSize = size
        if mode == .fit { fit(); return }
        rect.origin.x += (size.width - old.width) / 2
        rect.origin.y += (size.height - old.height) / 2
        rect.origin = clamped(rect)
    }

    public mutating func fit() {
        mode = .fit
        let s = fitScale
        let size = CGSize(width: naturalSize.width * s, height: naturalSize.height * s)
        rect = CGRect(x: (viewSize.width - size.width) / 2, y: (viewSize.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    public mutating func showActual(at point: CGPoint) {
        setScale(1, at: point)
        mode = .actual
    }

    public mutating func toggleFitActual(at point: CGPoint) {
        if mode == .fit { showActual(at: point) } else { fit() }
    }

    public mutating func zoom(by factor: CGFloat, at point: CGPoint) {
        let target = min(max(scale * factor, minScale), maxScale)
        // 全体表示の大きさをまたぐときは、いったんそこで止める
        let crosses = (scale > fitScale * 1.001 && target < fitScale) || (scale < fitScale * 0.999 && target > fitScale)
        if crosses || abs(target - fitScale) < fitScale * 0.001 { fit(); return }
        setScale(target, at: point)
        mode = .free
    }

    private mutating func setScale(_ target: CGFloat, at point: CGPoint) {
        guard rect.width > 0, rect.height > 0 else { return }
        let old = scale
        // 余白の上にカーソルがあるときは、いちばん近い画像の端を中心にする
        let p = CGPoint(x: min(max(point.x, rect.minX), rect.maxX), y: min(max(point.y, rect.minY), rect.maxY))
        let k = target / old
        var next = CGRect(x: p.x - (p.x - rect.minX) * k, y: p.y - (p.y - rect.minY) * k,
                          width: naturalSize.width * target, height: naturalSize.height * target)
        if target < old {
            // 縮小では、全体表示に近づくほど中央へ寄せる
            let end = clamped(next)
            let t = old > fitScale ? min(1, (old - target) / (old - fitScale)) : 1
            next.origin.x += (end.x - next.origin.x) * t
            next.origin.y += (end.y - next.origin.y) * t
        }
        rect = next
    }

    public mutating func pan(dx: CGFloat, dy: CGFloat) {
        func move(_ value: CGFloat, _ delta: CGFloat, _ view: CGFloat, _ image: CGFloat) -> CGFloat {
            let lo = image > view ? view - image : (view - image) / 2
            let hi = image > view ? 0 : (view - image) / 2
            return min(max(value + delta, min(lo, value)), max(hi, value))
        }
        rect.origin.x = move(rect.origin.x, dx, viewSize.width, rect.width)
        rect.origin.y = move(rect.origin.y, dy, viewSize.height, rect.height)
    }

    private func clamped(_ r: CGRect) -> CGPoint {
        func axis(_ v: CGFloat, _ view: CGFloat, _ image: CGFloat) -> CGFloat {
            image > view ? min(max(v, view - image), 0) : (view - image) / 2
        }
        return CGPoint(x: axis(r.minX, viewSize.width, r.width), y: axis(r.minY, viewSize.height, r.height))
    }
}

/// 「次へ」「前へ」の行き先
public enum Wrap { case none, toFirst, toLast }

public func step(from index: Int, by delta: Int, count: Int) -> (index: Int, wrap: Wrap) {
    let next = index + delta
    if next >= count { return (0, .toFirst) }
    if next < 0 { return (count - 1, .toLast) }
    return (next, .none)
}
