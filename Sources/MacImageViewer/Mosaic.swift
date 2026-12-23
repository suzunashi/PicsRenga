import AppKit
import ViewerCore

/// レンガ表示の並べ方を、一覧の部品に伝える
final class MosaicLayout: NSCollectionViewLayout {
    var ratios: [CGFloat] = []
    var rowHeight: CGFloat = 240
    /// となりとの間に見せる黒い線の太さ
    static let gap: CGFloat = 1
    /// 数が少ないときに、行をどこまで高くしてよいか
    var cap: CGFloat = 2.5
    private var items: [NSCollectionViewLayoutAttributes] = []
    private var width: CGFloat = 0

    override func prepare() {
        super.prepare()
        width = collectionView?.bounds.width ?? 0
        let frames = Justified.frames(ratios: ratios, width: width, target: rowHeight,
                                      scale: collectionView?.window?.backingScaleFactor ?? 2,
                                      gap: Self.gap, cap: cap)
        items = frames.enumerated().map { i, frame in
            let a = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: i, section: 0))
            a.frame = frame
            return a
        }
    }

    override var collectionViewContentSize: NSSize { NSSize(width: width, height: items.last?.frame.maxY ?? 0) }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        items.filter { $0.frame.intersects(rect) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        items.indices.contains(indexPath.item) ? items[indexPath.item] : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { newBounds.width != width }
}

/// レンガ表示に必要な縦横比を、裏で調べて覚えておく
final class AspectRatios {
    private var known: [String: CGFloat] = [:]
    private var run = 0
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 8
        q.qualityOfService = .userInitiated
        return q
    }()

    /// 先頭から続けて分かっている分の縦横比
    func ready(_ files: [ImageFile]) -> [CGFloat] {
        var result: [CGFloat] = []
        for file in files {
            guard let ratio = known[file.key] else { break }
            result.append(ratio)
        }
        return result
    }

    func cancel() {
        run += 1
        queue.cancelAllOperations()
    }

    /// まだ分からないものを前から調べる。まとまって分かるたびに update を呼ぶ。
    func load(_ files: [ImageFile], update: @escaping () -> Void) {
        cancel()
        let id = run
        let missing = files.filter { known[$0.key] == nil }
        var left = missing.count
        var isWaiting = false
        for file in missing {
            queue.addOperation { [weak self] in
                let ratio = Self.measure(file)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.known[file.key] = ratio
                    guard id == self.run else { return }
                    left -= 1
                    if left == 0 { update(); return }
                    guard !isWaiting else { return }
                    isWaiting = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        isWaiting = false
                        if id == self.run && left > 0 { update() }
                    }
                }
            }
        }
    }

    private static func measure(_ file: ImageFile) -> CGFloat {
        if !file.isVideo { return ImageDecoder.aspectRatio(url: file.url) ?? 1 }
        guard let image = Library.makeThumbnail(file) else { return 1 }
        return CGFloat(image.width) / CGFloat(image.height)
    }
}
