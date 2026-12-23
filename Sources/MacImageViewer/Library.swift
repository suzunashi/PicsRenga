import AppKit
import ViewerCore

/// 設定の保存
enum Settings {
    // 計測中は、ふだんの設定とキャッシュに触れない
    private static let d = DevHarness.isRequested ? UserDefaults(suiteName: "local.mac-image-viewer.dev")! : .standard
    static let defaultCacheBase: URL = DevHarness.cacheBase ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.mac-image-viewer", isDirectory: true)
    static let gigabyte: Int64 = 1_000_000_000

    static var thumbnailSize: Double {
        get { d.object(forKey: "thumbnailSize") as? Double ?? 240 }
        set { d.set(newValue, forKey: "thumbnailSize") }
    }
    /// 一枚絵ウィンドウの左端のサムネイル
    static var showsFilmstrip: Bool {
        get { d.object(forKey: "showsFilmstrip") as? Bool ?? true }
        set { d.set(newValue, forKey: "showsFilmstrip") }
    }
    /// 動画の音量(0〜1)
    static var volume: Double {
        get { d.object(forKey: "volume") as? Double ?? 0.7 }
        set { d.set(newValue, forKey: "volume") }
    }
    /// 左下で開いている一覧の見出し。一度も開閉していなければ、どれも閉じている。
    static var expandedLists: [String] {
        get { d.stringArray(forKey: "expandedLists") ?? [] }
        set { d.set(newValue, forKey: "expandedLists") }
    }
    /// レンガ表示にするか
    static var isMosaic: Bool {
        get { d.bool(forKey: "isMosaic") }
        set { d.set(newValue, forKey: "isMosaic") }
    }
    static var sortOrder: ImageOrder {
        get { ImageOrder(rawValue: d.string(forKey: "sortOrder") ?? "") ?? .name }
        set { d.set(newValue.rawValue, forKey: "sortOrder") }
    }
    static var lastFolder: URL? {
        get { d.string(forKey: "lastFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { d.set(newValue?.path, forKey: "lastFolder") }
    }
    /// 最近開いたフォルダ。新しい順。
    static let historyLimit = 20
    static var history: [URL] {
        get { (d.stringArray(forKey: "history") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { d.set(newValue.prefix(historyLimit).map(\.path), forKey: "history") }
    }
    static var favorites: [URL] {
        get { (d.stringArray(forKey: "favorites") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { d.set(newValue.map(\.path), forKey: "favorites") }
    }
    static var cacheBase: URL {
        get { d.string(forKey: "cacheBase").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultCacheBase }
        set { d.set(newValue == defaultCacheBase ? nil : newValue.path, forKey: "cacheBase") }
    }
    /// 0 は上限なし
    static var cacheLimitGB: Int {
        get { d.object(forKey: "cacheLimitGB") as? Int ?? 5 }
        set { d.set(newValue, forKey: "cacheLimitGB") }
    }
}

/// 画像の読み込み係をアプリ全体で共有する
enum Library {
    static let thumbnailPixels = 800

    static let store: ThumbnailStore = {
        try? FileManager.default.createDirectory(at: Settings.defaultCacheBase, withIntermediateDirectories: true)
        return ThumbnailStore(base: Settings.cacheBase, limit: Int64(Settings.cacheLimitGB) * Settings.gigabyte)
    }()

    static let thumbnails = KeyedLoader<CGImage>(
        memoryLimit: 600_000_000, localThreads: 6, remoteThreads: 6,
        // 一覧の先読みが、大きな画像の読み込みの邪魔をしないようにする
        preloadQoS: .utility,
        cost: { $0.bytesPerRow * $0.height },
        work: makeThumbnail)

    /// 保存済みの縮小画像があればそれを、なければ作って保存する
    static func makeThumbnail(_ file: ImageFile) -> CGImage? {
        if let saved = store.read(file.key) { return ImageDecoder.prepared(saved) ?? saved }
        let made = file.isVideo
            ? VideoDecoder.thumbnail(url: file.url, maxPixel: thumbnailPixels)
            : ImageDecoder.thumbnail(url: file.url, maxPixel: thumbnailPixels)
        if let made { store.write(file.key, made) }
        return made.map { ImageDecoder.prepared($0) ?? $0 }
    }

    /// フォルダのタイルに出す、さらに小さな画像。1つのフォルダで4枚使うので、読み込みの軽さを優先する。
    static let tiles = KeyedLoader<CGImage>(
        memoryLimit: 200_000_000, localThreads: 8, remoteThreads: 6,
        cost: { $0.bytesPerRow * $0.height },
        work: { file in
            if let saved = store.read(file.tileKey) { return ImageDecoder.prepared(saved) ?? saved }
            guard let made = makeThumbnail(file) else { return nil }
            guard let small = ImageDecoder.prepared(made, maxPixel: tilePixels) else { return made }
            store.write(file.tileKey, small)
            return small
        })
    static let tilePixels = 480

    static let fullImages = KeyedLoader<FullImage>(
        memoryLimit: 1_500_000_000, localThreads: 3, remoteThreads: 3,
        cost: \.cost, work: { ImageDecoder.full(url: $0.url) })
}
