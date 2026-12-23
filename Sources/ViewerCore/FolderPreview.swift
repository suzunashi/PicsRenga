import CryptoKit
import Foundation

/// フォルダのタイルに出す、中の最初の数枚。画像が足りなければ動画で補う。
/// 保存しておき、次からはフォルダを読み直さずに出す。
public struct FolderPreview: Codable, Equatable {
    private struct Item: Codable, Equatable {
        var path: String, flagPath: String
        var modified: Double, size: Int64
        var isRemote: Bool
    }
    /// 調べ始めた時点の、フォルダの更新日時と、そのときの時刻
    private let folderModified: Double
    private let takenAt: Double
    private let items: [Item]

    public var files: [ImageFile] {
        items.map {
            ImageFile(url: URL(fileURLWithPath: $0.path), modified: Date(timeIntervalSinceReferenceDate: $0.modified),
                      size: $0.size, isRemote: $0.isRemote, flagPath: $0.flagPath)
        }
    }

    public static func cacheKey(_ folder: URL) -> String {
        SHA256.hash(data: Data("folder|\(folder.path)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func modified(_ folder: URL) -> Double? {
        var s = stat()
        guard stat(folder.path, &s) == 0 else { return nil }
        return Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9
    }

    /// フォルダを読んで調べる。NASでは時間がかかる。
    public init(scanning folder: URL, count: Int) throws {
        takenAt = Date().timeIntervalSince1970
        // 読んでいる間の変化を見落とさないよう、日時は先に控える
        folderModified = Self.modified(folder) ?? 0
        items = try FolderScanner.first(count, in: folder).map {
            Item(path: $0.url.path, flagPath: $0.flagPath, modified: $0.modified.timeIntervalSinceReferenceDate,
                 size: $0.size, isRemote: $0.isRemote)
        }
    }

    /// いまも同じ内容か。フォルダと最初の数枚の日時だけを見るので、読み直すよりずっと速い。
    public func isCurrent(_ folder: URL) -> Bool {
        // 調べた直前に変わったフォルダは、そのあとの変化と日時で区別できないことがある
        guard let now = Self.modified(folder), now == folderModified, takenAt - folderModified > 2 else { return false }
        return files.allSatisfy { FolderScanner.image(atPath: $0.url.path) == $0 }
    }

    /// 出すものが同じか
    public func showsSame(_ other: FolderPreview) -> Bool { items == other.items }
}
