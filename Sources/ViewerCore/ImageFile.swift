import CryptoKit
import Foundation

public struct ImageFile: Hashable {
    public let url: URL
    public let name: String
    public let modified: Date
    public let size: Int64
    /// NASなど、ネットワーク越しのファイル
    public let isRemote: Bool
    /// 場所・更新日時・サイズから作る名前。画像が差し替わると別の値になる。
    public let key: String
    /// フラグの記録に使う場所。リンクをたどって開いても、同じファイルなら同じになる。
    public let flagPath: String

    /// フォルダのタイル用の、小さな画像を保存する名前
    public var tileKey: String {
        SHA256.hash(data: Data("tile|\(key)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public var isVideo: Bool { FolderScanner.videoExtensions.contains(url.pathExtension.lowercased()) }

    public init(url: URL, modified: Date, size: Int64, isRemote: Bool, flagPath: String? = nil) {
        self.flagPath = flagPath ?? url.path
        self.url = url
        self.name = url.lastPathComponent
        self.modified = modified
        self.size = size
        self.isRemote = isRemote
        let source = "\(url.path)|\(modified.timeIntervalSince1970)|\(size)"
        self.key = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func == (a: ImageFile, b: ImageFile) -> Bool { a.key == b.key }
    public func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

public enum ImageOrder: String, CaseIterable {
    case name, newest, oldest

    public var title: String {
        switch self {
        case .name: return "名前順"
        case .newest: return "日付の新しい順"
        case .oldest: return "日付の古い順"
        }
    }

    public func sort(_ files: [ImageFile]) -> [ImageFile] {
        func byName(_ a: ImageFile, _ b: ImageFile) -> Bool {
            a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        switch self {
        case .name: return files.sorted(by: byName)
        case .newest: return files.sorted { $0.modified == $1.modified ? byName($0, $1) : $0.modified > $1.modified }
        case .oldest: return files.sorted { $0.modified == $1.modified ? byName($0, $1) : $0.modified < $1.modified }
        }
    }
}

/// フォルダの読み取り。NASでは待たされるので、必ずメイン以外のスレッドで呼ぶ。
public enum FolderScanner {
    public static let extensions: Set<String> = [
        "jpg", "jpeg", "jpe", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp",
    ]
    /// Macが標準で再生できる動画
    public static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "qt", "3gp"]

    public static func isRemote(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
    }

    /// 直下のフォルダと画像(動画も含む)を、1回の読み取りでまとめて得る。フォルダは名前順、画像は並べ替え前。
    public static func contents(of folder: URL) throws -> (folders: [URL], images: [ImageFile]) {
        let remote = isRemote(folder)
        let real = folder.resolvingSymlinksInPath()
        var folders: [URL] = [], images: [ImageFile] = []
        for (url, values) in try list(folder, [.contentModificationDateKey, .fileSizeKey]) {
            if values.isDirectory == true {
                if values.isPackage != true { folders.append(url) }
            } else if values.isRegularFile == true,
                      extensions.union(videoExtensions).contains(url.pathExtension.lowercased()) {
                images.append(ImageFile(url: url, modified: values.contentModificationDate ?? .distantPast,
                                        size: Int64(values.fileSize ?? 0), isRemote: remote,
                                        flagPath: real.appendingPathComponent(url.lastPathComponent).path))
            }
        }
        return (byName(folders), images)
    }

    /// 名前順で最初の数枚。画像が足りなければ動画で補う。全部の日時などは調べないので、contents より速い。
    static func first(_ count: Int, in folder: URL) throws -> [ImageFile] {
        let real = folder.resolvingSymlinksInPath()
        // 場所の書き方が contents と違うと、保存済みの縮小画像を使えない
        let link = isLink(folder)
        let urls = try FileManager.default.contentsOfDirectory(at: link ? real : folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        func pick(_ extensions: Set<String>, _ count: Int) -> [ImageFile] {
            var found: [ImageFile] = []
            for url in byName(urls.filter { extensions.contains($0.pathExtension.lowercased()) }) {
                if found.count == count { break }
                let flagPath = real.appendingPathComponent(url.lastPathComponent).path
                if let file = image(at: link ? folder.appendingPathComponent(url.lastPathComponent) : url, flagPath: flagPath) { found.append(file) }
            }
            return found
        }
        let images = pick(extensions, count)
        return images + pick(videoExtensions, count - images.count)
    }

    /// 場所を指定してファイルを読む。見つからなければ nil。
    public static func image(atPath path: String) -> ImageFile? {
        image(at: URL(fileURLWithPath: path), flagPath: path)
    }

    private static func image(at url: URL, flagPath: String) -> ImageFile? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey, .volumeIsLocalKey]
        guard let v = try? url.resolvingSymlinksInPath().resourceValues(forKeys: keys), v.isRegularFile == true else { return nil }
        return ImageFile(url: url, modified: v.contentModificationDate ?? .distantPast, size: Int64(v.fileSize ?? 0),
                         isRemote: v.volumeIsLocal == false, flagPath: flagPath)
    }

    public static func subfolders(of folder: URL) throws -> [URL] {
        byName(try list(folder, []).filter { $0.1.isDirectory == true && $0.1.isPackage != true }.map(\.0))
    }

    private static func byName(_ urls: [URL]) -> [URL] {
        urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static func isLink(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    /// リンクは、リンク先の種類として扱う
    private static func list(_ folder: URL, _ extra: Set<URLResourceKey>) throws -> [(URL, URLResourceValues)] {
        let keys = extra.union([.isDirectoryKey, .isPackageKey, .isRegularFileKey, .isSymbolicLinkKey])
        // Dropboxのようなリンクのフォルダは、そのままでは中身を読めない
        let isLink = isLink(folder)
        let real = isLink ? folder.resolvingSymlinksInPath() : folder
        let urls = try FileManager.default.contentsOfDirectory(
            at: real, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        return urls.compactMap { found in
            guard var values = try? found.resourceValues(forKeys: keys) else { return nil }
            if values.isSymbolicLink == true {
                guard let target = try? found.resolvingSymlinksInPath().resourceValues(forKeys: keys) else { return nil }
                values = target
            }
            // 場所の名前は、たどってきた道筋のまま保つ(ツリーの展開で使う)
            let url = isLink ? folder.appendingPathComponent(found.lastPathComponent, isDirectory: values.isDirectory == true) : found
            return (url, values)
        }
    }
}
