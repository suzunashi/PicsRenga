import AppKit

/// 動画だと分かるように、サムネイルに重ねる再生の印
final class PlayMark: CAShapeLayer {
    private let triangle = CAShapeLayer()

    override init() {
        super.init()
        fillColor = NSColor(white: 0, alpha: 0.55).cgColor
        strokeColor = NSColor(white: 1, alpha: 0.9).cgColor
        triangle.fillColor = NSColor.white.cgColor
        addSublayer(triangle)
        actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "path": NSNull()]
        triangle.actions = ["path": NSNull()]
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func place(center: CGPoint, diameter d: CGFloat) {
        frame = CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
        lineWidth = max(1, d * 0.04)
        path = CGPath(ellipseIn: bounds, transform: nil)
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: d * 0.39, y: d * 0.28), CGPoint(x: d * 0.39, y: d * 0.72), CGPoint(x: d * 0.74, y: d * 0.5)])
        p.closeSubpath()
        triangle.path = p
    }
}
