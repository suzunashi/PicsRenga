import Darwin
import Foundation

/// ファイルを1つずつ削除する。ふだんはゴミ箱に入れ、完全に消すのは、そうしてよいと言われたときだけ。
public enum FileTrash {
    public enum Failure: Error, Equatable {
        /// ゴミ箱が使えない場所
        case noTrash
        case isLink, isLocked, noPermission, changed, missing, readOnly
        case other(String)

        public var message: String {
            switch self {
            case .noTrash: return "ゴミ箱が使えない場所にあります"
            case .isLink: return "リンクのファイルは削除できません"
            case .isLocked: return "ファイルがロックされています"
            case .noPermission: return "削除の許可がありません"
            case .changed: return "一覧に出たあとで、中身が変わっています"
            case .missing: return "ファイルが見つかりません"
            case .readOnly: return "書き込みができないディスクです"
            case .other(let text): return text
            }
        }

        static func from(_ error: Error) -> Failure {
            if let error = error as? Failure { return error }
            if let error = error as? FileMover.Failure {
                switch error {
                case .isLink: return .isLink
                case .isLocked: return .isLocked
                case .noPermission: return .noPermission
                case .system(ENOENT): return .missing
                case .system(EROFS): return .readOnly
                default: return .other(error.message)
                }
            }
            let e = error as NSError
            if e.domain == NSCocoaErrorDomain {
                switch e.code {
                case NSFeatureUnsupportedError: return .noTrash
                case NSFileWriteNoPermissionError: return .noPermission
                case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .missing
                case NSFileWriteVolumeReadOnlyError: return .readOnly
                default: break
                }
            }
            return .other(e.localizedDescription)
        }
    }

    public static func systemTrash(_ url: URL) throws { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }

    /// ゴミ箱に入れたら true、完全に消したら false を返す。
    /// permanently でも、ゴミ箱が使えるならゴミ箱に入れる。消すのは、ゴミ箱が使えないと分かったときだけ。
    public static func discard(_ file: ImageFile, permanently: Bool, trash: (URL) throws -> Void = systemTrash) throws -> Bool {
        let url = URL(fileURLWithPath: file.flagPath)
        do {
            try FileMover.checkSource(url)
            do {
                try trash(url)
                return true
            } catch {
                guard permanently, Failure.from(error) == .noTrash else { throw error }
            }
            // 見ていたものと同じファイルかを、消す直前に確かめる
            let now = try FileMover.checkSource(url)
            let modified = Double(now.st_mtimespec.tv_sec) + Double(now.st_mtimespec.tv_nsec) / 1e9
            guard now.st_size == file.size, abs(modified - file.modified.timeIntervalSince1970) < 0.01 else { throw Failure.changed }
            guard unlink(url.path) == 0 else { throw FileMover.Failure.last() }
            return false
        } catch {
            throw Failure.from(error)
        }
    }
}
