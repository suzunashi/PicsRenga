import Foundation

/// ホイールの信号を「次へ(1)」「前へ(-1)」に直す
public struct WheelStepper {
    /// トラックパッドのように細かく動くものは、この距離ごとに1枚送る
    static let distance = 40.0
    /// 細かく動くものが、1回の動作で何枚も通り過ぎないための間隔(秒)
    static let interval = 0.12
    private var sum = 0.0
    private var lastStep = -Double.infinity

    public init() {}

    /// delta は下へ送る向きが負。サムネイルの並びを送る向きと同じになる。
    public mutating func step(delta: Double, isPrecise: Bool, isStart: Bool, time: Double) -> Int {
        guard delta != 0 else { return 0 }
        // ふつうのホイールは、速く回しても1目盛りで1枚
        guard isPrecise else { return delta < 0 ? 1 : -1 }
        if isStart || sum * delta < 0 { sum = 0 }
        sum += delta
        guard abs(sum) >= Self.distance, time - lastStep >= Self.interval else { return 0 }
        defer { sum = 0; lastStep = time }
        return sum < 0 ? 1 : -1
    }
}
