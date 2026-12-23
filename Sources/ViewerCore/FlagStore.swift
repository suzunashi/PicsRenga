import Foundation

/// ファイルに付けたフラグの記録。元のファイルは書き換えず、アプリ側の1つのファイルに保存する。
/// メインスレッドから使う。
public final class FlagStore {
    public static let count = 10

    struct Entry: Codable {
        var flags: [Int]
        /// 移動や名前の変更のあとで、ファイルを探し直すための手がかり
        var bookmark: Data?
    }
    private struct Contents: Codable {
        var version = 1
        var labels: [String]
        var entries: [String: Entry]
    }

    private let file: URL
    private var labels: [String]
    private var entries: [String: Entry] = [:]
    private let disk = DispatchQueue(label: "flag-store", qos: .utility)
    /// フラグの付け外しや名前の変更のたびに呼ばれる
    public var onChange: (() -> Void)?

    public init(file: URL, defaultLabels: [String]) {
        self.file = file
        labels = defaultLabels
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let saved = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: file))
            entries = saved.entries
            for (i, label) in saved.labels.prefix(labels.count).enumerated() where !label.isEmpty { labels[i] = label }
        } catch {
            // 読めない記録を上書きで失わないよう、別の名前で残す
            let kept = file.deletingPathExtension().appendingPathExtension("broken-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: file, to: kept)
        }
    }

    public func label(_ flag: Int) -> String { labels[flag] }

    public func setLabel(_ flag: Int, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        labels[flag] = text
        changed()
    }

    public func flags(of path: String) -> [Int] { entries[path]?.flags ?? [] }

    public func paths(with flag: Int) -> [String] { entries.filter { $0.value.flags.contains(flag) }.map(\.key) }

    public var counts: [Int] {
        var result = Array(repeating: 0, count: Self.count)
        for entry in entries.values { for flag in entry.flags where result.indices.contains(flag) { result[flag] += 1 } }
        return result
    }

    /// 全部に付いていれば外し、そうでなければ全部に付ける
    public func toggle(_ flag: Int, paths: [String]) {
        let remove = paths.allSatisfy { flags(of: $0).contains(flag) }
        var added: [String] = []
        for path in paths {
            var entry = entries[path] ?? Entry(flags: [], bookmark: nil)
            if remove {
                entry.flags.removeAll { $0 == flag }
            } else if !entry.flags.contains(flag) {
                entry.flags = (entry.flags + [flag]).sorted()
            }
            if entry.flags.isEmpty {
                entries[path] = nil
            } else {
                if entry.bookmark == nil { added.append(path) }
                entries[path] = entry
            }
        }
        changed()
        makeBookmarks(added)
    }

    public func clear(paths: [String]) {
        paths.forEach { entries[$0] = nil }
        changed()
    }

    /// アプリの中でファイルを移動したとき、フラグも移す。画面への知らせ(onChange)は、まとめて呼び出し側で行う。
    public func relocate(from: String, to: String) {
        // すでに reconcile が見つけて移していれば、何もしない
        guard var entry = entries.removeValue(forKey: from) else { return }
        entry.bookmark = nil
        entries[to] = entry
        save()
        makeBookmarks([to])
    }

    private func makeBookmarks(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        // NASでは時間がかかることがあるので、裏で作る
        disk.async {
            let made = paths.compactMap { path in
                (try? URL(fileURLWithPath: path).bookmarkData()).map { (path, $0) }
            }
            DispatchQueue.main.async {
                for (path, data) in made { self.entries[path]?.bookmark = data }
                self.save()
            }
        }
    }

    /// 元の場所に見当たらないファイルを探し、移動先が分かればフラグを引き継ぐ。
    /// 見つからないものは、NASが外れているだけかもしれないので、記録を消さずに残す。
    public func reconcile(completion: @escaping () -> Void = {}) {
        let snapshot = entries
        disk.async {
            var moves: [(from: String, to: String, bookmark: Data?)] = []
            for (path, entry) in snapshot {
                guard let data = entry.bookmark, !FileManager.default.fileExists(atPath: path) else { continue }
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                                         relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
                let found = url.resolvingSymlinksInPath()
                guard found.path != path, FileManager.default.fileExists(atPath: found.path),
                      !found.pathComponents.contains(".Trash"), !found.pathComponents.contains(".Trashes") else { continue }
                moves.append((path, found.path, (try? found.bookmarkData()) ?? data))
            }
            DispatchQueue.main.async {
                for move in moves {
                    guard let old = self.entries.removeValue(forKey: move.from) else { continue }
                    let merged = Set(old.flags + self.flags(of: move.to)).sorted()
                    self.entries[move.to] = Entry(flags: merged, bookmark: move.bookmark)
                }
                if !moves.isEmpty { self.changed() }
                completion()
            }
        }
    }

    private func changed() {
        save()
        onChange?()
    }

    private func save() {
        let contents = Contents(labels: labels, entries: entries)
        disk.async { [file] in
            guard let data = try? JSONEncoder().encode(contents) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    /// 書き込みが終わるまで待つ(アプリの終了時に使う)
    public func waitForSaves() { disk.sync {} }
}
