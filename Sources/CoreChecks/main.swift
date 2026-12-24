import CoreGraphics
import Foundation
import ImageIO
import ViewerCore

// 計算とキャッシュの動作確認。失敗があれば終了コード1で終わる。
var failures = 0
func check(_ ok: Bool, _ name: String) {
    print(ok ? "  OK  \(name)" : "  NG  \(name)")
    if !ok { failures += 1 }
}
func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }

func image(_ w: Int, _ h: Int, alpha: Bool = false) -> CGImage {
    let info: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue)!
    for i in 0..<40 {
        c.setFillColor(CGColor(red: Double(i % 7) / 7, green: Double(i % 5) / 5, blue: Double(i % 3) / 3, alpha: 1))
        c.fill(CGRect(x: i * w / 40, y: 0, width: w / 40 + 1, height: h))
    }
    return c.makeImage()!
}
func save(_ image: CGImage, _ url: URL, _ type: String, orientation: Int = 1) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)!
    CGImageDestinationAddImage(d, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    precondition(CGImageDestinationFinalize(d))
}

print("表示位置の計算")
var v = Viewport()
v.resize(CGSize(width: 1920, height: 1000))
v.setNewImage(naturalSize: CGSize(width: 3000, height: 2000))
check(near(v.rect.height, 1000) && near(v.rect.width, 1500) && near(v.rect.minX, 210), "横長の画像が全体表示で収まる")
let p = CGPoint(x: 700, y: 300)
let u = (p.x - v.rect.minX) / v.rect.width, w = (p.y - v.rect.minY) / v.rect.height
for _ in 0..<8 { v.zoom(by: 1.15, at: p) }
check(near((p.x - v.rect.minX) / v.rect.width, u) && near((p.y - v.rect.minY) / v.rect.height, w), "拡大してもカーソル下の場所が動かない")
check(near(v.rect.width / v.rect.height, 1.5), "拡大しても縦横比が変わらない")
var stopped = false
for _ in 0..<30 where !stopped { v.zoom(by: 0.87, at: p); stopped = v.mode == .fit }
check(stopped && near(v.rect.minX, 210), "縮小していくと、全体表示の大きさでいったん止まる")
v.zoom(by: 0.8, at: p)
check(near(v.rect.width, 1200) && near(v.rect.midX, 960) && near(v.rect.midY, 500), "さらに縮小すると、中央で小さくなる")
v.zoom(by: 2, at: p)
check(v.mode == .fit, "小さい状態から拡大しても、全体表示で止まる")
v.zoom(by: 4, at: p); v.pan(dx: 99999, dy: 99999)
check(near(v.rect.minX, 0) && near(v.rect.minY, 0), "ドラッグで画像の外まで行かない")
v.resize(CGSize(width: 1000, height: 1000)); v.fit()
check(near(v.rect.width, 1000), "ウィンドウの大きさに合わせ直す")
v.setNewImage(naturalSize: CGSize(width: 50, height: 100))
check(near(v.rect.height, 1000) && near(v.rect.width, 500), "小さい画像は引き伸ばす")
v.toggleFitActual(at: p); check(near(v.rect.height, 100), "実寸表示")
v.toggleFitActual(at: p); check(near(v.rect.height, 1000), "全体表示に戻す")
check(step(from: 4, by: 1, count: 5) == (0, .toFirst) && step(from: 0, by: -1, count: 5) == (4, .toLast)
      && step(from: 1, by: 1, count: 5) == (2, .none), "最初と最後のつながり")

let fm = FileManager.default
let temp = fm.temporaryDirectory.appendingPathComponent("viewer-checks-\(UUID().uuidString)")
let pics = temp.appendingPathComponent("画像"), cacheA = temp.appendingPathComponent("A"), cacheB = temp.appendingPathComponent("B")
for d in [pics, cacheA, cacheB, pics.appendingPathComponent("子フォルダ")] {
    try! fm.createDirectory(at: d, withIntermediateDirectories: true)
}

print("フォルダと画像の読み取り")
let sample = image(400, 200)
for (name, type) in [("10.jpg", "public.jpeg"), ("2.PNG", "public.png"), ("1.heic", "public.heic"), ("3.gif", "com.compuserve.gif"),
                     ("4.tiff", "public.tiff"), ("5.bmp", "com.microsoft.bmp")] {
    save(sample, pics.appendingPathComponent(name), type)
}
save(sample, pics.appendingPathComponent("6.jpg"), "public.jpeg", orientation: 6)
save(sample, pics.appendingPathComponent("子フォルダ/x.jpg"), "public.jpeg")
try! Data("メモ".utf8).write(to: pics.appendingPathComponent("メモ.txt"))
try! Data("壊れた画像".utf8).write(to: pics.appendingPathComponent("7.jpg"))
let files = ImageOrder.name.sort(try! FolderScanner.contents(of: pics).images)
check(files.map(\.name) == ["1.heic", "2.PNG", "3.gif", "4.tiff", "5.bmp", "6.jpg", "7.jpg", "10.jpg"], "直下の画像だけを番号順に並べる")
check(try! FolderScanner.contents(of: pics).folders.map(\.lastPathComponent) == ["子フォルダ"], "一覧に出すフォルダを読む")
let link = temp.appendingPathComponent("リンク")
try! fm.createSymbolicLink(at: link, withDestinationURL: pics)
check(try! FolderScanner.subfolders(of: link).map(\.path) == [link.path + "/子フォルダ"]
      && FolderScanner.subfolders(of: temp).contains { $0.lastPathComponent == "リンク" }, "リンクのフォルダもたどれる")
check(try! FolderScanner.subfolders(of: pics).map(\.lastPathComponent) == ["子フォルダ"], "フォルダだけをツリーに出す")
for f in files where f.name != "7.jpg" {
    let full = ImageDecoder.full(url: f.url), thumb = ImageDecoder.thumbnail(url: f.url, maxPixel: 100)
    let size = f.name == "6.jpg" ? CGSize(width: 200, height: 400) : CGSize(width: 400, height: 200)
    let tall = size.height > size.width
    check(full?.pixelSize == size && full.map { ($0.image.height > $0.image.width) == tall } == true
          && thumb.map { max($0.width, $0.height) == 100 && ($0.height > $0.width) == tall } == true, "\(f.name) を正しい向きで読む")
}
let broken = files.first { $0.name == "7.jpg" }!
check(ImageDecoder.full(url: broken.url) == nil && ImageDecoder.thumbnail(url: broken.url, maxPixel: 100) == nil, "壊れた画像で落ちない")

let clip = ImageFile(url: URL(fileURLWithPath: "/x/a.MOV"), modified: .distantPast, size: 1, isRemote: false)
check(clip.isVideo && !broken.isVideo, "動画と画像を見分ける")

print("一時保存")
func cachedFiles(_ base: URL) -> [URL] {
    (fm.enumerator(at: base, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { ["jpg", "png"].contains($0.pathExtension) }
}
func key(_ i: Int) -> String { ImageFile(url: URL(fileURLWithPath: "/x/\(i)"), modified: .distantPast, size: 1, isRemote: false).key }
let store = ThumbnailStore(base: cacheA, limit: 0)
store.waitForMaintenance()
for i in 0..<10 { store.write(key(i), sample) }
store.write(key(99), image(400, 200, alpha: true))
let actual = cachedFiles(cacheA).reduce(Int64(0)) { $0 + Int64(try! $1.resourceValues(forKeys: [.fileSizeKey]).fileSize!) }
check(store.read(key(3))?.width == 400 && store.read(key(99)) != nil && store.read(key(55)) == nil, "保存したものを読み出せる")
check(store.usage == actual && actual > 0, "使用量が実際のサイズと合う")
let mine = cacheA.appendingPathComponent("\(ThumbnailStore.folderName)/大事な写真.jpg")
let mine2 = cacheA.appendingPathComponent("家族.jpg")
for m in [mine, mine2] { try! fm.copyItem(at: pics.appendingPathComponent("10.jpg"), to: m) }
for i in 0..<10 {
    let url = cachedFiles(cacheA).first { $0.lastPathComponent.hasPrefix(key(i)) }!
    try! fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(i - 20) * 86400)], ofItemAtPath: url.path)
}
store.limit = actual / 2
store.waitForMaintenance()
check(store.usage <= actual / 2 && store.usage > 0, "上限を超えた分を消す")
check(store.read(key(0)) == nil && store.read(key(9)) != nil, "長く見ていないものから消す")
store.move(to: cacheB); store.waitForMaintenance()
check(Set(cachedFiles(cacheA).map(\.lastPathComponent)) == ["大事な写真.jpg", "家族.jpg"], "保存先を変えると前の縮小画像だけ消え、ほかのファイルは残る")
store.write(key(1), sample)
check(cachedFiles(cacheB).count == 1, "新しい保存先に保存する")
store.clear(); store.waitForMaintenance()
check(cachedFiles(cacheB).isEmpty && store.usage == 0, "すべて消去")
store.move(to: temp.appendingPathComponent("外れたディスク")); store.waitForMaintenance()
store.write(key(1), sample)
check(!store.isAvailable && !fm.fileExists(atPath: temp.appendingPathComponent("外れたディスク").path), "保存先がないときは勝手に作らない")

print("レンガ表示")
var seed: UInt64 = 7
func random() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 40) / CGFloat(1 << 24) }
for n in [1, 2, 3, 7, 50, 500] {
    let ratios = (0..<n).map { _ in [1.5, 0.667, 1.0, 1.778, 0.4 + random() * 2][Int(random() * 4.99)] }
    let f = Justified.frames(ratios: ratios, width: 1085, target: 240)
    var gapless = f.count == n, shape = true
    var i = 0
    while i < f.count {
        let row = f[i...].prefix { $0.minY == f[i].minY }
        gapless = gapless && row.first!.minX == 0 && zip(row, row.dropFirst()).allSatisfy { $0.maxX == $1.minX && $0.height == $1.height }
        if n >= 7 { gapless = gapless && row.last!.maxX == 1085 }
        i = row.endIndex
        if i < f.count { gapless = gapless && f[i].minY == row.first!.maxY }
    }
    for (r, a) in zip(f, ratios) { shape = shape && abs(r.width - r.height * a) <= 1.5 }
    check(gapless && shape, "\(n)枚をすき間なく、縦横比を保って並べる")
}
for n in [1, 2, 7, 500] {
    let ratios = (0..<n).map { _ in 0.5 + random() * 1.5 }
    let f = Justified.frames(ratios: ratios, width: 1085, target: 240, gap: 1)
    var ok = f.count == n, i = 0
    while i < f.count {
        let row = f[i...].prefix { $0.minY == f[i].minY }
        ok = ok && zip(row, row.dropFirst()).allSatisfy { $1.minX - $0.maxX == 1 } && (n < 7 || row.last!.maxX == 1085)
        i = row.endIndex
        if i < f.count { ok = ok && f[i].minY - row.first!.maxY == 1 }
    }
    for (r, a) in zip(f, ratios) { ok = ok && abs(r.width - r.height * a) <= 1.5 }
    check(ok, "\(n)枚の間を、縦も横もちょうど1だけ空ける")
}
check(ImageDecoder.aspectRatio(url: pics.appendingPathComponent("6.jpg")) == 0.5
      && ImageDecoder.aspectRatio(url: pics.appendingPathComponent("10.jpg")) == 2, "縦横比を正しい向きで読む")

print("フラグ")
func waitUntilDone(_ body: (@escaping () -> Void) -> Void) {
    var done = false
    body { done = true }
    let limit = Date().addingTimeInterval(5)
    while !done && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
}
let names = (0..<10).map { "名前\($0)" }
let flagFile = temp.appendingPathComponent("記録/flags.json")
let real = temp.resolvingSymlinksInPath()
let a = real.appendingPathComponent("画像/10.jpg"), b = real.appendingPathComponent("画像/2.PNG")
var flags = FlagStore(file: flagFile, defaultLabels: names)
let before = try! Data(contentsOf: a)
flags.toggle(3, paths: [a.path]); flags.toggle(3, paths: [a.path, b.path]); flags.toggle(7, paths: [a.path])
check(flags.flags(of: a.path) == [3, 7] && flags.flags(of: b.path) == [3] && flags.counts[3] == 2, "1つのファイルに複数のフラグを付ける")
flags.toggle(3, paths: [a.path, b.path])
check(flags.flags(of: a.path) == [7] && flags.flags(of: b.path).isEmpty, "全部に付いていれば外す")
flags.setLabel(7, " お気に入りの旅 "); flags.setLabel(2, "  ")
waitUntilDone { flags.reconcile(completion: $0) }
RunLoop.main.run(until: Date().addingTimeInterval(0.1)); flags.waitForSaves()
flags = FlagStore(file: flagFile, defaultLabels: names)
check(flags.flags(of: a.path) == [7] && flags.label(7) == "お気に入りの旅" && flags.label(2) == "名前2", "保存して読み直せる")
check(try! Data(contentsOf: a) == before, "元のファイルは変わらない")
let fromLink = try! FolderScanner.contents(of: link).images.first { $0.name == "10.jpg" }!
check(flags.flags(of: fromLink.flagPath) == [7], "リンクから開いても同じフラグが見える")
let moved = real.appendingPathComponent("画像/子フォルダ/改名.jpg")
try! fm.moveItem(at: a, to: moved)
waitUntilDone { flags.reconcile(completion: $0) }
check(flags.flags(of: moved.path) == [7] && flags.flags(of: a.path).isEmpty, "移動と改名のあとも、フラグを引き継ぐ")
try! fm.removeItem(at: moved)
waitUntilDone { flags.reconcile(completion: $0) }
check(flags.counts[7] == 1 && FolderScanner.image(atPath: moved.path) == nil, "見つからないファイルの記録は残す")
flags.waitForSaves()
try! Data("壊れた記録".utf8).write(to: flagFile)
_ = FlagStore(file: flagFile, defaultLabels: names)
check(try! fm.contentsOfDirectory(atPath: flagFile.deletingLastPathComponent().path).contains { $0.contains("broken") }, "読めない記録は別名で残す")

print("フォルダのタイル")
do {
    let box = real.appendingPathComponent("タイル")
    try! fm.createDirectory(at: box.appendingPathComponent("0.jpg"), withIntermediateDirectories: true)
    func put(_ name: String, _ size: Int, _ day: Double) {
        let u = box.appendingPathComponent(name)
        try! Data(count: size).write(to: u)
        try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: day + 0.123456789)], ofItemAtPath: u.path)
    }
    /// フォルダの日時を過去にして、「調べた直前に変わった」扱いを避ける
    func settle() { try! fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: box.path) }
    func look(_ u: URL = box) -> FolderPreview { try! FolderPreview(scanning: u, count: 4) }
    func names(_ p: FolderPreview) -> [String] { p.files.map(\.name) }
    for n in ["10.png", "2.jpg", "メモ.txt", "a.mp4", "b.mov"] { put(n, 10, 1_600_000_000) }
    settle()
    var p = look()
    check(names(p) == ["2.jpg", "10.png", "a.mp4", "b.mov"], "画像を先に、足りない分を動画で補う")
    let listed = try! FolderScanner.contents(of: box).images
    check(p.files.allSatisfy(listed.contains), "一覧の縮小画像と同じものを使える")
    let saved = try! JSONDecoder().decode(FolderPreview.self, from: JSONEncoder().encode(p))
    check(saved == p && saved.files == p.files && saved.isCurrent(box), "保存して読み直しても、変わっていないと分かる")
    for (title, change) in [("画像を足した", { put("1.jpg", 10, 1_600_000_000) }), ("消した", { try! fm.removeItem(at: box.appendingPathComponent("1.jpg")) }),
                            ("名前を変えた", { try! fm.moveItem(at: box.appendingPathComponent("10.png"), to: box.appendingPathComponent("3.png")) })] as [(String, () -> Void)] {
        p = look(); change()
        check(!p.isCurrent(box) && !p.showsSame(look()), "\(title)ら、古いと分かる")
        settle()
    }
    p = look()
    // 開いたまま中身だけ書き換えると、フォルダの日時は変わらない
    let h = try! FileHandle(forWritingTo: box.appendingPathComponent("2.jpg")); try! h.write(contentsOf: Data(count: 99)); try! h.close()
    check(!p.isCurrent(box), "同じ名前のまま描き換えても、古いと分かる")
    put("9.txt", 1, 0)
    check(!look().isCurrent(box), "調べる直前に変わったフォルダは、次も調べ直す")
    let alias = real.appendingPathComponent("タイルのリンク")
    try! fm.createSymbolicLink(at: alias, withDestinationURL: box); settle()
    check(look(alias).isCurrent(alias) && look(alias).files.allSatisfy(try! FolderScanner.contents(of: alias).images.contains), "リンクのフォルダでも同じ")
    try! fm.removeItem(at: alias); try! fm.removeItem(at: box)
    check(!p.isCurrent(box), "フォルダがなくなったら、古いと分かる")
    store.move(to: cacheB); store.waitForMaintenance()
    store.writeData(key(7), Data(count: 300)); store.writeData(key(7), Data(count: 200))
    check(store.readData(key(7))?.count == 200 && store.usage == 200, "タイルの記録も容量に数える")
    store.clear(); store.waitForMaintenance()
    check(store.readData(key(7)) == nil && store.usage == 0, "消去でタイルの記録も消える")
}

let small = ImageDecoder.prepared(image(400, 200, alpha: true), maxPixel: 100)!, opaqueSmall = ImageDecoder.prepared(image(100, 300), maxPixel: 150)!
check(small.width == 100 && small.height == 50 && small.alphaInfo == .premultipliedFirst && opaqueSmall.width == 50 && opaqueSmall.height == 150
      && opaqueSmall.alphaInfo == .noneSkipFirst && ImageDecoder.prepared(sample, maxPixel: 4000)?.width == sample.width, "タイル用に、縦横比と透明を保って小さくする")

print("ファイルの削除")
do {
    // 本物のゴミ箱は使わず、代わりのフォルダに入れる
    let base = real.appendingPathComponent("削除"), bin = real.appendingPathComponent("削除のゴミ箱")
    for u in [base, bin] { try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
    let toBin: (URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }
    let noBin: (URL) throws -> Void = { _ in throw CocoaError(.featureUnsupported) }
    func file(_ name: String) -> ImageFile {
        let u = base.appendingPathComponent(name)
        try! Data("写真".utf8).write(to: u)
        return FolderScanner.image(atPath: u.path)!
    }
    func exists(_ f: ImageFile) -> Bool { FileManager.default.fileExists(atPath: f.url.path) }
    func failure(_ f: ImageFile, _ permanently: Bool, _ trash: (URL) throws -> Void) -> FileTrash.Failure? {
        do { _ = try FileTrash.discard(f, permanently: permanently, trash: trash); return nil } catch { return error as? FileTrash.Failure }
    }
    let a = file("a.jpg"), b = file("b.jpg"), c = file("c.jpg"), d = file("d.jpg"), e = file("e.jpg")
    check((try? FileTrash.discard(a, permanently: false, trash: toBin)) == true && !exists(a)
          && FileManager.default.fileExists(atPath: bin.appendingPathComponent("a.jpg").path), "ゴミ箱に入れる")
    check((try? FileTrash.discard(b, permanently: true, trash: toBin)) == true
          && FileManager.default.fileExists(atPath: bin.appendingPathComponent("b.jpg").path), "完全に消してよいときも、ゴミ箱が使えればゴミ箱に入れる")
    check(failure(c, false, noBin) == .noTrash && exists(c), "ゴミ箱が使えないとき、許しがなければ消さない")
    check((try? FileTrash.discard(c, permanently: true, trash: noBin)) == false && !exists(c), "許しがあれば完全に消す")
    check(failure(c, true, noBin) == .missing, "もうないファイル")
    check(failure(d, true, { _ in throw CocoaError(.fileWriteNoPermission) }) == .noPermission && exists(d), "ほかの理由の失敗では消さない")
    try! Data("別の写真".utf8).write(to: d.url)
    check(failure(d, true, noBin) == .changed && exists(d), "見ていたものと中身が違えば消さない")
    chflags(e.url.path, UInt32(UF_IMMUTABLE))
    check(failure(e, true, noBin) == .isLocked && failure(e, false, toBin) == .isLocked && exists(e), "ロックされたファイルは消さない")
    chflags(e.url.path, 0)
    let link = base.appendingPathComponent("link.jpg")
    try! FileManager.default.createSymbolicLink(at: link, withDestinationURL: e.url)
    check(failure(FolderScanner.image(atPath: link.path)!, true, noBin) == .isLink && exists(e), "リンクのファイルは消さない")
}

print("ファイルの移動")
typealias Failure = FileMover.Failure
func failure(_ body: () throws -> Void) -> Failure? {
    do { try body(); return nil } catch { return error as? Failure ?? .system(-1) }
}
// CHECK_VOLUME に別のディスクの場所を渡すと、本当にディスクをまたいで確かめる
let other = ProcessInfo.processInfo.environment["CHECK_VOLUME"].map { URL(fileURLWithPath: $0).appendingPathComponent("確認-\(UUID().uuidString)") }
for (title, across, base) in [("同じディスク", false, real.appendingPathComponent("移動A")), ("写して移す", true, real.appendingPathComponent("移動B"))]
    + (other.map { [("別のディスク", false, $0)] } ?? []) {
    let here = real.appendingPathComponent("元-\(title)")
    for u in [here, base] { try! fm.createDirectory(at: u, withIntermediateDirectories: true) }
    let source = here.appendingPathComponent("写真 é.jpg"), goal = base.appendingPathComponent("写真 é.jpg")
    let data = Data((0..<9_000_001).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
    let day = Date(timeIntervalSince1970: 1_500_000_000)
    func make() {
        try! data.write(to: source)
        setxattr(source.path, "local.tag", "赤", 3, 0, 0)
        try! fm.setAttributes([.modificationDate: day, .creationDate: day], ofItemAtPath: source.path)
    }
    func go(_ m: FileMove) throws { if across { try FileMover.copyAcross(m) } else { try FileMover.move(m) } }
    func isIntact(_ u: URL) -> Bool { (try? Data(contentsOf: u)) == data }
    func names(_ u: URL) -> [String] { try! fm.contentsOfDirectory(atPath: u.path).filter { !$0.hasPrefix("._") }.sorted() }
    let m = FileMove(from: source, to: goal)
    make()
    let ok = failure { try go(m) } == nil
    let info = try? fm.attributesOfItem(atPath: goal.path)
    check(ok && isIntact(goal) && names(here).isEmpty && names(base).count == 1
          && abs((info?[.modificationDate] as? Date ?? .distantPast).timeIntervalSince(day)) < 2
          && getxattr(goal.path, "local.tag", nil, 0, 0, 0) == 3, "\(title): 中身・日付・タグを保って移る")
    check(abs((info?[.creationDate] as? Date ?? .distantPast).timeIntervalSince(day)) < 2, "\(title): 作成日も保つ")
    check(failure { try go(m.reversed) } == nil && isIntact(source) && names(base).isEmpty, "\(title): 元に戻せる")
    try! Data("先客".utf8).write(to: goal)
    check(failure { try go(m) } == .exists && isIntact(source) && (try? Data(contentsOf: goal)) == Data("先客".utf8) && names(base).count == 1,
          "\(title): 同じ名前があれば、どちらも変えない")
    let (ready, conflicts) = FileMover.split([m, FileMove(from: here.appendingPathComponent("別.jpg"), to: base.appendingPathComponent("別.jpg")),
                                              FileMove(from: real.appendingPathComponent("別.JPG"), to: base.appendingPathComponent("別.JPG"))])
    let fresh = FileMover.renamed(conflicts, avoiding: ready)
    check(ready.count == 1 && fresh.map(\.to.lastPathComponent) == ["写真 é 2.jpg", "別 2.JPG"], "\(title): 重なる名前を見つけて、空いた名前を付ける")
    try! fm.removeItem(at: goal)
    check(failure { try go(FileMove(from: source, to: base.appendingPathComponent("ない/x.jpg"))) } == .system(ENOENT) && isIntact(source), "\(title): 移動先がなければ元のまま")
    if across || base == other {
        func broken(_ name: String, _ expected: Failure, _ body: () throws -> Void) {
            check(failure(body) == expected && isIntact(source) && names(base).isEmpty, "\(title): \(name)、元を残して写しを片づける")
            make()
        }
        broken("写しが壊れたら", .mismatch) {
            try FileMover.copyAcross(m, afterCopy: { u in
                let h = try! FileHandle(forWritingTo: u); try! h.seek(toOffset: 5_000_000); try! h.write(contentsOf: Data([1, 2, 3])); try! h.close()
            })
        }
        var calls = 0
        broken("途中でやめたら", .cancelled) { try FileMover.copyAcross(m, isCancelled: { calls += 1; return calls > 2 }) }
        broken("元を消せなかったら", .noPermission) { try FileMover.copyAcross(m, remove: { _ in errno = EPERM; return -1 }) }
        try! fm.setAttributes([.immutable: true], ofItemAtPath: source.path)
        check(failure { try go(m) } == .isLocked && isIntact(source) && names(base).isEmpty, "\(title): ロックされたファイルは動かさない")
        try! fm.setAttributes([.immutable: false], ofItemAtPath: source.path)
        try! fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: here.path)
        check(failure { try go(m) } == .noPermission && isIntact(source) && names(base).isEmpty, "\(title): 元のフォルダに書けなければ、写す前にやめる")
        try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: here.path)
        // 写している間に元が書き換わった
        check(failure { try FileMover.copyAcross(m, afterCopy: { _ in try! Data("新しい中身".utf8).write(to: source) }) } == .changed
              && (try? Data(contentsOf: source)) == Data("新しい中身".utf8) && names(base).isEmpty, "\(title): 途中で元が変わったら、新しい方を残す")
    }
}
if let other { try? fm.removeItem(at: other) }
let shortcut = real.appendingPathComponent("リンク.jpg")
try! fm.createSymbolicLink(at: shortcut, withDestinationURL: b)
check(failure { try FileMover.move(FileMove(from: shortcut, to: real.appendingPathComponent("移動A/リンク.jpg"))) } == .isLink, "リンクのファイルは動かさない")
flags = FlagStore(file: temp.appendingPathComponent("記録2/flags.json"), defaultLabels: names)
flags.toggle(4, paths: [b.path])
let b2 = real.appendingPathComponent("移動A/2.PNG")
try! FileMover.move(FileMove(from: b, to: b2))
flags.relocate(from: FileMover.realPath(b), to: FileMover.realPath(b2))
waitUntilDone { flags.reconcile(completion: $0) }
flags.waitForSaves()
check(FlagStore(file: temp.appendingPathComponent("記録2/flags.json"), defaultLabels: names).flags(of: b2.path) == [4]
      && flags.flags(of: b.path).isEmpty, "移動すると、フラグも付いていく")

print("ホイール")
var wheel = WheelStepper()
check([-1, -7, 0.1].map { wheel.step(delta: $0, isPrecise: false, isStart: false, time: 0) } == [1, 1, -1], "ふつうのホイールは、1目盛りで1枚")
check((0..<9).map { wheel.step(delta: -15, isPrecise: true, isStart: $0 == 0, time: Double($0) * 0.05) } == [0, 0, 1, 0, 0, 1, 0, 0, 1],
      "細かく動くものは、一定の距離で1枚")
check((0..<10).map { wheel.step(delta: 100, isPrecise: true, isStart: $0 == 0, time: 1 + Double($0) * 0.01) }.reduce(0, +) == -1, "勢いよく送っても、通り過ぎない")

print("読み込み係")
let loader = KeyedLoader<NSNumber>(memoryLimit: 1000, localThreads: 1, remoteThreads: 1, cost: { _ in 1 }) { f in
    Thread.sleep(forTimeInterval: 0.02); return NSNumber(value: f.size)
}
func fake(_ i: Int) -> ImageFile { ImageFile(url: URL(fileURLWithPath: "/f/\(i)"), modified: .distantPast, size: Int64(i), isRemote: false) }
var order: [Int] = []
loader.preload((0..<20).map(fake))
loader.request(fake(19)) { order.append($0!.intValue) }
loader.request(fake(18)) { order.append($0!.intValue) }
let cancelled = loader.request(fake(30)) { _ in order.append(-1) }
loader.cancel(cancelled)
func waitUntil(_ done: () -> Bool) {
    let limit = Date().addingTimeInterval(5)
    while !done() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
}
waitUntil { order.count >= 2 }
// 依頼の時点で実行中だった分などを除き、先読みに追い越されていないこと
check(Set(order) == [18, 19] && (0..<18).filter { loader.cached(fake($0)) != nil }.count <= 3, "いま見ている画像を先読みより先に読む")
waitUntil { (0..<20).allSatisfy { loader.cached(fake($0)) != nil } }
check((0..<20).allSatisfy { loader.cached(fake($0)) != nil } && loader.cached(fake(30)) == nil, "先読みが続き、取り消した分は読まない")

try? fm.removeItem(at: temp)
print(failures == 0 ? "すべて成功" : "失敗 \(failures)件")
exit(failures == 0 ? 0 : 1)
