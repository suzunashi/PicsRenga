import AVFoundation
import CoreGraphics

public enum VideoDecoder {
    /// 一覧用の1コマ。真っ黒な出だしを避けるため、1秒目あたりを使う。
    public static func thumbnail(url: URL, maxPixel: Int) -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        let second = CMTime(value: 1, timescale: 1)
        generator.requestedTimeToleranceBefore = second
        generator.requestedTimeToleranceAfter = second
        return (try? generator.copyCGImage(at: second, actualTime: nil))
            ?? (try? generator.copyCGImage(at: .zero, actualTime: nil))
    }
}
