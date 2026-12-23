import CoreGraphics
import Foundation
import ImageIO

public final class FullImage {
    public let image: CGImage
    /// 元画像の画素数(向きの補正後)
    public let pixelSize: CGSize
    /// 動くGIFなどの場合だけ、再生用に元データを持つ
    public let animationData: Data?

    init(image: CGImage, pixelSize: CGSize, animationData: Data?) {
        self.image = image
        self.pixelSize = pixelSize
        self.animationData = animationData
    }

    public var cost: Int { image.bytesPerRow * image.height + (animationData?.count ?? 0) }
}

public enum ImageDecoder {
    /// 画面に一度に渡せる画像の一辺の上限
    static let maxSide = 16384

    public static func thumbnail(url: URL, maxPixel: Int) -> CGImage? {
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, noCache) else { return nil }
        return scaled(source, maxPixel: maxPixel)
    }

    /// 画面にそのまま渡せる形に描き直す(必要なら小さくする)。
    /// ファイルから読んだままの画像は、画面に出すときにメインスレッドでもう一度展開され、一覧が引っかかる。
    public static func prepared(_ image: CGImage, maxPixel: Int = .max) -> CGImage? {
        let scale = min(1, Double(maxPixel) / Double(max(image.width, image.height)))
        let w = max(1, Int((Double(image.width) * scale).rounded())), h = max(1, Int((Double(image.height) * scale).rounded()))
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let rgb = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                                bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipFirst : .premultipliedFirst).rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }

    /// 縦横比(幅÷高さ、向きの補正後)。画像の先頭だけを読むので速い。
    public static func aspectRatio(url: URL) -> CGFloat? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else { return nil }
        return (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? h / w : w / h
    }

    public static func full(url: URL) -> FullImage? {
        guard let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let image: CGImage?
        if orientation == 1 && max(w, h) <= maxSide {
            image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        } else {
            image = scaled(source, maxPixel: min(max(w, h), maxSide))
        }
        guard let image else { return nil }
        let size = orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        let animatedTypes = ["com.compuserve.gif", "public.png", "org.webmproject.webp"]
        let type = CGImageSourceGetType(source) as String? ?? ""
        let animated = CGImageSourceGetCount(source) > 1 && animatedTypes.contains(type)
        return FullImage(image: image, pixelSize: size, animationData: animated ? data : nil)
    }

    private static func scaled(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary)
    }
}
