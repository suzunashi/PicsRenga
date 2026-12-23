import CryptoKit
import Darwin
import Foundation

public struct FileMove: Equatable {
    public let from: URL
    public let to: URL
    public init(from: URL, to: URL) { self.from = from; self.to = to }
    public var reversed: FileMove { FileMove(from: to, to: from) }
}

/// ファイルを1つずつ安全に移動する。すでにあるファイルは決して上書きしない。
/// 別のディスクへは、写しを読み直して元と同じだと確かめてから、元のファイルを消す。
public enum FileMover {
    public enum Failure: Error, Equatable {
        case exists, isLink, isLocked, noPermission, changed, mismatch, cancelled
        case system(Int32)

        public var message: String {
            switch self {
            case .exists: return "同じ名前のファイルがあります"
            case .isLink: return "リンクのファイルは移動できません"
            case .isLocked: return "ファイルがロックされています"
            case .noPermission: return "書き込みの許可がありません"
            case .changed: return "移動の途中でファイルが変更されました"
            case .mismatch: return "写しが元のファイルと一致しませんでした"
            case .cancelled: return "途中でやめました"
            case .system(ENOENT): return "ファイルか移動先が見つかりません"
            case .system(ENOSPC), .system(EDQUOT): return "移動先の空き容量が足りません"
            case .system(EROFS): return "移動先は書き込みができないディスクです"
            case .system(let code): return String(cString: strerror(code))
            }
        }

        static func last() -> Failure { from(errno) }
        static func from(_ code: Int32) -> Failure {
            switch code {
            case EEXIST: return .exists
            case EACCES, EPERM: return .noPermission
            default: return .system(code)
            }
        }
    }

    /// 写している途中のファイルの名前の頭。隠しファイルなので一覧には出ない。
    public static let temporaryPrefix = ".PicsRenga移動中-"

    // MARK: 計画

    /// リンクをたどった本当の場所。フラグの記録と同じ書き方になる。
    public static func realPath(_ url: URL) -> String {
        url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
    }

    static func exists(_ url: URL) -> Bool {
        var s = stat()
        return lstat(url.path, &s) == 0
    }

    private static func identity(_ url: URL) -> String { url.path.precomposedStringWithCanonicalMapping.lowercased() }

    /// そのまま移動できるものと、同じ名前がすでにあるものに分ける
    public static func split(_ moves: [FileMove]) -> (ready: [FileMove], conflicts: [FileMove]) {
        var taken: Set<String> = []
        var ready: [FileMove] = [], conflicts: [FileMove] = []
        for move in moves {
            if exists(move.to) || !taken.insert(identity(move.to)).inserted { conflicts.append(move) } else { ready.append(move) }
        }
        return (ready, conflicts)
    }

    /// 同じ名前のものに「名前 2.jpg」のような空いている名前を付ける
    public static func renamed(_ conflicts: [FileMove], avoiding ready: [FileMove]) -> [FileMove] {
        var taken = Set(ready.map { identity($0.to) })
        return conflicts.map { move in
            let folder = move.to.deletingLastPathComponent()
            let ext = move.to.pathExtension, base = move.to.deletingPathExtension().lastPathComponent
            var n = 2
            while true {
                let url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                if !exists(url) && taken.insert(identity(url)).inserted { return FileMove(from: move.from, to: url) }
                n += 1
            }
        }
    }

    // MARK: 移動

    /// 時間がかかるので、メイン以外のスレッドで呼ぶ。progress には、写した・確かめた量が渡る(同じディスクの中では呼ばれない)。
    public static func move(_ move: FileMove, isCancelled: () -> Bool = { false }, progress: (Int64) -> Void = { _ in }) throws {
        try checkSource(move.from)
        do {
            try rename(move.from, move.to)
        } catch Failure.system(EXDEV) {
            try copyAcross(move, isCancelled: isCancelled, progress: progress)
        }
    }

    @discardableResult
    static func checkSource(_ url: URL) throws -> stat {
        var s = stat()
        guard lstat(url.path, &s) == 0 else { throw Failure.last() }
        if s.st_mode & S_IFMT == S_IFLNK { throw Failure.isLink }
        guard s.st_mode & S_IFMT == S_IFREG else { throw Failure.system(EINVAL) }
        if s.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) != 0 { throw Failure.isLocked }
        return s
    }

    /// 移動先に何かあれば失敗する改名
    private static func rename(_ from: URL, _ to: URL) throws {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        // この安全な改名に対応していないNASなどでは、先に確かめてから改名する
        guard code == ENOTSUP || code == EINVAL else { throw Failure.from(code) }
        if exists(to) { throw Failure.exists }
        guard Darwin.rename(from.path, to.path) == 0 else { throw Failure.last() }
    }

    /// 別のディスクへの移動。afterCopy と remove は、失敗したときの動きを確かめるためのもの。
    public static func copyAcross(_ move: FileMove, isCancelled: () -> Bool = { false }, progress: (Int64) -> Void = { _ in },
                                  afterCopy: (URL) -> Void = { _ in }, remove: (String) -> Int32 = { unlink($0) }) throws {
        let before = try checkSource(move.from)
        // 写し終えてから「元を消せない」とならないよう、先に確かめる
        guard access(move.from.deletingLastPathComponent().path, W_OK) == 0 else { throw Failure.last() }
        if exists(move.to) { throw Failure.exists }
        let temporary = move.to.deletingLastPathComponent().appendingPathComponent(temporaryPrefix + UUID().uuidString)
        var copy = temporary
        var isDone = false
        defer { if !isDone { unlink(copy.path) } }

        let sent = try write(move.from, to: temporary, isCancelled, progress)
        afterCopy(temporary)
        let received = try digest(temporary, isCancelled, progress)
        guard sent == received else { throw Failure.mismatch }
        if isCancelled() { throw Failure.cancelled }
        try rename(temporary, move.to)
        copy = move.to

        let after = try checkSource(move.from)
        guard after.st_ino == before.st_ino, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else { throw Failure.changed }
        guard remove(move.from.path) == 0 else { throw Failure.last() }
        isDone = true
    }

    private static let chunk = 4 << 20

    private static func write(_ from: URL, to: URL, _ isCancelled: () -> Bool, _ progress: (Int64) -> Void) throws -> SHA256.Digest {
        let input = open(from.path, O_RDONLY)
        guard input >= 0 else { throw Failure.last() }
        defer { close(input) }
        let output = open(to.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard output >= 0 else { throw Failure.last() }
        var isOpen = true
        defer { if isOpen { close(output) } }
        var hash = SHA256()
        try read(input, isCancelled) { bytes in
            var sent = 0
            while sent < bytes.count {
                let n = Darwin.write(output, bytes.baseAddress! + sent, bytes.count - sent)
                if n < 0 { if errno == EINTR { continue }; throw Failure.last() }
                sent += n
            }
            hash.update(bufferPointer: bytes)
            progress(Int64(bytes.count))
        }
        // 日付やタグなども引き継ぐ
        guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_STAT)) == 0 else { throw Failure.last() }
        if fcntl(output, F_FULLFSYNC) != 0 && fsync(output) != 0 { throw Failure.last() }
        isOpen = false
        guard close(output) == 0 else { throw Failure.last() }
        let dates = try FileManager.default.attributesOfItem(atPath: from.path)
        try? FileManager.default.setAttributes(dates.filter { $0.key == .creationDate || $0.key == .modificationDate }, ofItemAtPath: to.path)
        return hash.finalize()
    }

    /// 手元に残っている控えではなく、ディスクから読み直す
    private static func digest(_ url: URL, _ isCancelled: () -> Bool, _ progress: (Int64) -> Void) throws -> SHA256.Digest {
        let input = open(url.path, O_RDONLY)
        guard input >= 0 else { throw Failure.last() }
        defer { close(input) }
        _ = fcntl(input, F_NOCACHE, 1)
        var hash = SHA256()
        try read(input, isCancelled) {
            hash.update(bufferPointer: $0)
            progress(Int64($0.count))
        }
        return hash.finalize()
    }

    private static func read(_ input: Int32, _ isCancelled: () -> Bool, _ body: (UnsafeRawBufferPointer) throws -> Void) throws {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: 16384)
        defer { buffer.deallocate() }
        while true {
            if isCancelled() { throw Failure.cancelled }
            let n = Darwin.read(input, buffer.baseAddress, chunk)
            if n < 0 { if errno == EINTR { continue }; throw Failure.last() }
            if n == 0 { return }
            try body(UnsafeRawBufferPointer(rebasing: buffer[0..<n]))
        }
    }
}
