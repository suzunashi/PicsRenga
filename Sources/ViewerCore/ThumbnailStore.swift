import CoreGraphics
import Foundation
import ImageIO

/// 縮小画像のディスク保存。
/// 指定されたフォルダの中に専用フォルダを作り、自分が作った名前のファイルだけを読み書き・削除する。
public final class ThumbnailStore {
    public static let folderName = "MacImageViewer-Cache"
    private let lock = NSLock()
    private var _base: URL
    private var _limit: Int64
    private var _usage: Int64 = 0
    private var generation = 0
    private let maintenance = DispatchQueue(label: "thumbnail-store", qos: .utility)

    /// limit が 0 以下なら上限なし
    public init(base: URL, limit: Int64) {
        _base = base
        _limit = limit
        maintenance.async { self.recount(); self.trim() }
    }

    public var base: URL { lock.withLock { _base } }
    public var usage: Int64 { lock.withLock { _usage } }
    public var limit: Int64 {
        get { lock.withLock { _limit } }
        set { lock.withLock { _limit = newValue }; maintenance.async { self.trim() } }
    }
    /// 外付けディスクが外れているときなどは false。その間は保存せずに動く。
    public var isAvailable: Bool { FileManager.default.isWritableFile(atPath: base.path) }

    private static func root(_ base: URL) -> URL { base.appendingPathComponent(folderName, isDirectory: true) }

    private static func location(_ base: URL, _ key: String, _ ext: String) -> URL {
        root(base).appendingPathComponent(String(key.prefix(2)), isDirectory: true).appendingPathComponent("\(key).\(ext)")
    }

    public func read(_ key: String) -> CGImage? {
        let base = self.base
        for ext in ["jpg", "png"] {
            let url = Self.location(base, key, ext)
            guard let data = try? Data(contentsOf: url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(
                    source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { continue }
            Self.markUsed(url)
            return image
        }
        return nil
    }

    /// 更新日時を「最後に見た日時」として使う
    private static func markUsed(_ url: URL) {
        if let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
           Date().timeIntervalSince(date) > 3600 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
    }

    /// 縮小画像のほかに覚えておく小さなデータ。消去や容量の上限は、縮小画像と同じに扱う。
    public func readData(_ key: String) -> Data? {
        let url = Self.location(base, key, "json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        Self.markUsed(url)
        return data
    }

    public func writeData(_ key: String, _ data: Data) { save(key, data, "json") }

    public func write(_ key: String, _ image: CGImage) {
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, (opaque ? "public.jpeg" : "public.png") as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return }
        save(key, data as Data, opaque ? "jpg" : "png")
    }

    private func save(_ key: String, _ data: Data, _ ext: String) {
        let (base, started) = lock.withLock { (_base, generation) }
        guard FileManager.default.fileExists(atPath: base.path) else { return }
        let url = Self.location(base, key, ext)
        let replaced = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch { return }
        // 書いている間に消去や保存先の変更があったら、残さない
        let over: Bool? = lock.withLock {
            guard started == generation else { return nil }
            _usage += Int64(data.count) - replaced
            return _limit > 0 && _usage > _limit
        }
        guard let over else { try? FileManager.default.removeItem(at: url); return }
        if over { maintenance.async { self.trim() } }
    }

    /// 縮小画像をすべて消す
    public func clear(completion: @escaping () -> Void = {}) {
        lock.withLock { generation += 1 }
        maintenance.async {
            Self.removeAll(in: self.base)
            self.recount()
            DispatchQueue.main.async(execute: completion)
        }
    }

    /// 保存先を変え、前の保存先の縮小画像は消す
    public func move(to newBase: URL, completion: @escaping () -> Void = {}) {
        let old: URL = lock.withLock {
            let old = _base
            _base = newBase
            generation += 1
            return old
        }
        maintenance.async {
            if old.standardizedFileURL.path != newBase.standardizedFileURL.path { Self.removeAll(in: old) }
            self.recount()
            DispatchQueue.main.async(execute: completion)
        }
    }

    public func waitForMaintenance() { maintenance.sync {} }

    private struct Entry { let url: URL; let size: Int64; let used: Date }

    private static func isHex(_ s: String, _ count: Int) -> Bool {
        s.count == count && s.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// このアプリが作った名前のファイルだけを数える
    private static func entries(in base: URL) -> [Entry] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        var found: [Entry] = []
        for sub in (try? fm.contentsOfDirectory(at: root(base), includingPropertiesForKeys: nil)) ?? []
        where isHex(sub.lastPathComponent, 2) {
            for url in (try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: keys)) ?? [] {
                guard ["jpg", "png", "json"].contains(url.pathExtension),
                      isHex(url.deletingPathExtension().lastPathComponent, 64),
                      let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                found.append(Entry(url: url, size: Int64(v.fileSize ?? 0), used: v.contentModificationDate ?? .distantPast))
            }
        }
        return found
    }

    private static func removeAll(in base: URL) {
        var folders = Set<URL>()
        for entry in entries(in: base) {
            try? FileManager.default.removeItem(at: entry.url)
            folders.insert(entry.url.deletingLastPathComponent())
        }
        // rmdir は空のフォルダしか消さない
        for folder in folders { rmdir(folder.path) }
        rmdir(root(base).path)
    }

    private func recount() {
        let total = Self.entries(in: base).reduce(0) { $0 + $1.size }
        lock.withLock { _usage = total }
    }

    /// 上限を超えたら、長く見ていないものから上限の9割まで減らす
    private func trim() {
        let (base, limit, usage) = lock.withLock { (_base, _limit, _usage) }
        guard limit > 0, usage > limit else { return }
        let all = Self.entries(in: base).sorted { $0.used < $1.used }
        var total = all.reduce(0) { $0 + $1.size }
        for entry in all where total > limit * 9 / 10 {
            if (try? FileManager.default.removeItem(at: entry.url)) != nil { total -= entry.size }
        }
        lock.withLock { _usage = total }
    }
}
