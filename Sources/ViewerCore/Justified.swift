import CoreGraphics

/// 敷き詰め表示の並べ方。縦横比を変えず、切り取らずに、すべての行を横幅いっぱいにそろえる。
public enum Justified {
    /// 各行に入れる枚数を決める。行の高さが target に近くなる組み合わせを、全体で選ぶ。
    static func rows(ratios: [CGFloat], width: CGFloat, target: CGFloat, gap: CGFloat = 0) -> [Range<Int>] {
        let n = ratios.count
        guard n > 0, width > 0, target > 0 else { return [] }
        var best = Array(repeating: CGFloat.infinity, count: n + 1)
        var start = Array(repeating: 0, count: n + 1)
        best[0] = 0
        for end in 1...n {
            var sum: CGFloat = 0
            for first in stride(from: end - 1, through: 0, by: -1) {
                sum += ratios[first]
                let height = max(1, width - gap * CGFloat(end - first - 1)) / sum
                // これ以上詰めると低くなりすぎる
                if height < target * 0.4 && first < end - 1 { break }
                let off = height > target ? height / target - 1 : target / height - 1
                let cost = best[first] + off * off
                if cost < best[end] { best[end] = cost; start[end] = first }
            }
        }
        var result: [Range<Int>] = []
        var end = n
        while end > 0 { result.append(start[end]..<end); end = start[end] }
        return result.reversed()
    }

    /// 上から順の置き場所(y は下向き)。となりとの間は、どこもちょうど gap になる。
    /// cap は、数が少ないときに行をどこまで高くしてよいか(target の何倍か)。
    public static func frames(ratios: [CGFloat], width: CGFloat, target: CGFloat, scale: CGFloat = 2,
                              gap: CGFloat = 0, cap: CGFloat = 2.5) -> [CGRect] {
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        var frames: [CGRect] = []
        frames.reserveCapacity(ratios.count)
        var y: CGFloat = 0
        for row in rows(ratios: ratios, width: width, target: target, gap: gap) {
            let sum = ratios[row].reduce(0, +)
            // 画像が1〜2枚しかないときに、巨大にならないようにする
            let gaps = gap * CGFloat(row.count - 1)
            let full = max(1, width - gaps) / sum
            let height = min(full, target * cap)
            let bottom = snap(y + height)
            let isFull = height >= full - 0.5 / sum
            var x: CGFloat = 0, edge: CGFloat = 0
            for i in row {
                x += ratios[i] * height
                let next = isFull && i == row.upperBound - 1 ? width : snap(x)
                frames.append(CGRect(x: edge, y: y, width: next - edge, height: bottom - y))
                edge = next + gap
                x += gap
            }
            y = bottom + gap
        }
        return frames
    }
}
