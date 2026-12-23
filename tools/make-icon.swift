// アプリのアイコンを描いて、Resources/AppIcon.icns を作る
// 使い方: swift tools/make-icon.swift(プロジェクトのフォルダで実行)
import AppKit

func color(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
func hsl(_ h: CGFloat, _ s: CGFloat, _ l: CGFloat) -> CGColor {
    func part(_ n: CGFloat) -> CGFloat {
        let k = (n + h / 30).truncatingRemainder(dividingBy: 12)
        return l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1))
    }
    return CGColor(srgbRed: part(0), green: part(8), blue: part(4), alpha: 1)
}

/// 真上から時計回り。色相環を8等分した順。
let petals: [CGColor] = [hsl(0, 0.85, 0.54), hsl(45, 0.95, 0.52), hsl(90, 0.70, 0.48), hsl(135, 0.70, 0.42),
                         hsl(180, 0.80, 0.44), hsl(225, 0.85, 0.58), hsl(270, 0.75, 0.58), hsl(315, 0.80, 0.55)]

func draw(_ px: Int) -> Data {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let k = CGFloat(px) / 1024
    c.scaleBy(x: k, y: k)
    // 土台。Macのアイコンの標準に合わせ、まわりに余白を取る。
    let base = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185.4, cornerHeight: 185.4, transform: nil)
    c.saveGState()
    // 影の大きさは拡大縮小の影響を受けないので、自分で合わせる
    c.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: color(0x000000, 0.3))
    c.addPath(base); c.setFillColor(color(0x1B1C22)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(base); c.clip()
    c.addPath(base); c.setStrokeColor(color(0x3A3B42)); c.setLineWidth(8); c.strokePath()
    c.restoreGState()
    // 図柄は 200×200 の枠で決めてある
    c.translateBy(x: 512, y: 512)
    c.scaleBy(x: 4.12, y: 4.12)
    for petal in petals {
        c.addLines(between: [CGPoint(x: 0, y: 80), CGPoint(x: 16, y: 43), CGPoint(x: 0, y: 6), CGPoint(x: -16, y: 43)])
        c.closePath()
        c.setFillColor(petal)
        c.fillPath()
        c.rotate(by: -.pi / 4)
    }
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try! p.run(); p.waitUntilExit()
try! draw(1024).write(to: URL(fileURLWithPath: "Resources/AppIcon.png"))
try? FileManager.default.removeItem(at: set)
exit(p.terminationStatus)
