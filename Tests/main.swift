import Foundation
import ImageIO

// Minimal portable test runner: each check is counted; any failure exits non-zero.
var passed = 0
var failed = 0
func check(_ condition: @autoclosure () throws -> Bool, _ label: String, line: Int = #line) {
    do {
        if try condition() { passed += 1 } else { failed += 1; print("FAIL line \(line): \(label)") }
    } catch { failed += 1; print("FAIL line \(line): \(label) threw \(error)") }
}

// Menu bar choice, including upgrades from versions without a style key.
let suite = "QuickLoop.tests." + UUID().uuidString
let settings = UserDefaults(suiteName: suite)!
check(MenuHeader.title(version: "1.2.3") == "Quick Loop 1.2.3 · by Morphine", "menu version and credit")
check(MenuHeader.title(version: nil) == "Quick Loop · by Morphine", "missing menu version")
check(MenuHeader.title(version: "  ") == MenuHeader.title(version: nil), "blank menu version")
check(MenuBarIcon.selected(in: settings) == .loop, "default wordmark")
settings.set("unknown", forKey: MenuBarIcon.key)
check(MenuBarIcon.selected(in: settings) == .loop, "invalid preference fallback")
settings.set(true, forKey: "menuBarHidden")
for style in [MenuBarIcon.infinity, .loop] {
    style.select(in: settings)
    check(MenuBarIcon.selected(in: UserDefaults(suiteName: suite)!) == style, "remember icon selection")
    check(settings.bool(forKey: "menuBarHidden"), "icon change preserves visibility")
    let icon = style.image(resources: URL(fileURLWithPath: "Resources"))
    check(icon.isTemplate, "system tint")
    check(icon.size.width == (style == .loop ? 33 : 18) && icon.size.height == 18, "icon dimensions")
}
settings.removePersistentDomain(forName: suite)
for scale in [1, 2] {
    let n = 18 * scale
    let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    MenuBarIcon.drawInfinity(in: ctx)
    let pixels = ctx.data!.assumingMemoryBound(to: UInt8.self)
    func value(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * scale) * n + x * scale] }
    check(value(5,9) > 240 && value(13,9) > 240, "open infinity lobes")
    check(value(9,9) < 80 && value(1,9) < 160 && value(17,9) < 160, "infinity crossing and ends")
}

check(KeyboardRegistration.mask == 1024, "request keyboard only")
check(!KeyboardRegistration.accepts(10, enabled: true), "mouse-only live tap cannot receive Space")
check(!KeyboardRegistration.accepts(1024, enabled: false), "disabled keyboard tap")
check(KeyboardRegistration.accepts(1024, enabled: true), "enabled keyboard tap")
check(KeyboardRegistration.accepts(1034, enabled: true), "combined tap with keyboard")

// MARK: Pure navigation logic
func url(_ name: String) -> URL { URL(fileURLWithPath: "/test/" + name) }
let images = PhotoNavigation.sorted([url("IMG_10.CR3"), url("IMG_2.CR3"), url("IMG_1.CR3")])
check(images.map(\.lastPathComponent) == ["IMG_1.CR3", "IMG_2.CR3", "IMG_10.CR3"], "natural order")
check(PhotoNavigation.next(in: images, current: images[0], direction: 1) == images[1], "forward")
check(PhotoNavigation.next(in: images, current: images[2], direction: 1) == images[0], "wrap forward")
check(PhotoNavigation.next(in: images, current: images[0], direction: -1) == images[2], "wrap backward")
check(PhotoNavigation.next(in: images, current: url("missing.jpg"), direction: 1) == nil, "missing current")
check(PhotoNavigation.next(in: [images[0]], current: images[0], direction: 1) == images[0], "single loops to itself")
check(PhotoNavigation.next(in: [images[0]], current: images[0], direction: -1) == images[0], "single loops backward")
check(PhotoNavigation.next(in: [], current: images[0], direction: 1) == nil, "empty list")
for d in [Int.min, 0, 2, Int.max] { check(PhotoNavigation.next(in: images, current: images[0], direction: d) == nil, "invalid direction \(d)") }
check(PhotoNavigation.next(in: images, current: url("./IMG_1.CR3"), direction: 1) == images[1], "standardized path")
check(PhotoNavigation.sorted([]).isEmpty, "sort empty")
check(PhotoNavigation.sorted(Array(images.reversed())) == images, "sort reversed")
for direction in [-1, 1] {
    var current = images[0]
    for _ in 0..<images.count { current = PhotoNavigation.next(in: images, current: current, direction: direction)! }
    check(current == images[0], "full cycle \(direction)")
}

// Extension filtering (case-insensitive; sidecars and documents rejected).
for name in ["photo.NEF", "photo.jpg", "съёмка 01.RW2", "a.b.CR3", "x.HeIc", "x.tif", "x.DNG", "x.psd", "x.srw", "x.pef", "x.orf", "x.rwl", "x.raf", "x.nrw", "x.arw", "x.cr2", "x.jpeg", "x.heif", "x.tiff", "x.png"] {
    check(PhotoNavigation.isPhotoName(name), "photo \(name)")
}
for name in ["photo.xmp", "file.pdf", "photo", "photo.CR3.xmp", ".jpg", "photo.", "x.jpegxl", "IMG.MOV"] {
    check(!PhotoNavigation.isPhotoName(name), "not photo \(name)")
}
check(PhotoNavigation.isPhoto(url("A.JPG")), "URL helper")

// Natural order details and deterministic ties.
check(PhotoNavigation.precedes("IMG_2.jpg", "IMG_10.jpg"), "numeric runs")
check(PhotoNavigation.precedes("a.jpg", "B.jpg"), "case-insensitive primary order")
check(PhotoNavigation.precedes("img.jpg", "IMG.jpg") != PhotoNavigation.precedes("IMG.jpg", "img.jpg"), "tie broken deterministically")
check(!PhotoNavigation.precedes("x.jpg", "x.jpg"), "irreflexive")

// Finder retry backoff never becomes a permanent lockout.
check(PhotoNavigation.canAttemptFinder(now: 0, retryAfter: 0), "retry at zero")
check(!PhotoNavigation.canAttemptFinder(now: 10, retryAfter: 12), "backoff active")
check(PhotoNavigation.canAttemptFinder(now: 12, retryAfter: 12), "backoff boundary")
check(PhotoNavigation.canAttemptFinder(now: 14, retryAfter: 12), "backoff expired")

// Regression (0.1.9): navigation must recover without the menu when the tap is
// missing, independent of icon visibility; a healthy tap needs no idle timer.
check(PhotoNavigation.needsRecoveryTimer(enabled: true, tapHealthy: false), "recover missing tap")
check(!PhotoNavigation.needsRecoveryTimer(enabled: true, tapHealthy: true), "no idle timer when healthy")
check(!PhotoNavigation.needsRecoveryTimer(enabled: false, tapHealthy: false), "no timer when disabled")

// A stuck request stops swallowing arrows after the timeout (fail open).
check(PhotoNavigation.shouldSwallowWhileBusy(busySince: 100, now: 100.5), "coalesce while busy")
check(!PhotoNavigation.shouldSwallowWhileBusy(busySince: 100, now: 100 + PhotoNavigation.busyTimeout), "stuck request passes through")

// Streaming neighbour search equals sorted navigation for every element.
let shuffled = (1...57).map { "IMG_\($0).ARW" }.shuffled()
let ordered = shuffled.sorted(by: PhotoNavigation.precedes)
var scanAgrees = true
for (i, name) in ordered.enumerated() {
    for direction in [-1, 1] {
        var scan = NeighbourScan(selected: name)
        shuffled.forEach { scan.add($0) }
        if scan.target(direction: direction) != ordered[(i + direction + ordered.count) % ordered.count] { scanAgrees = false }
    }
}
check(scanAgrees, "streaming scan matches sorted order in both directions")
var emptyScan = NeighbourScan(selected: "a.jpg")
check(emptyScan.target(direction: 1) == nil, "scan without current item")
emptyScan.add("a.jpg")
check(emptyScan.target(direction: 1) == "a.jpg" && emptyScan.target(direction: -1) == "a.jpg", "scan single item")

// MARK: Filesystem-backed cache
let fm = FileManager.default
let tempFolder = fm.temporaryDirectory.appendingPathComponent("QuickLoopTests-" + UUID().uuidString)
try fm.createDirectory(at: tempFolder, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tempFolder) }
// Explicit Finder groups never expand to all photos in the directory.
do {
    let root = tempFolder.appendingPathComponent("selection", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func file(_ name: String) -> URL { root.appendingPathComponent(name) }
    let folder = file("album.jpg")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let a = file("Кадр 2.JPEG"), b = file("Кадр 10.RAF"), c = file("Кадр 11.rw2")
    let notes = file("notes.txt"), newline = file("a\nb.DNG")
    for url in [a,b,c,notes,newline,file("Кадр 3.cr3"),file("album.jpg/inner.jpg")] {
        try Data([1]).write(to: url)
    }
    let link = file("link.jpg")
    try fm.createSymbolicLink(at: link, withDestinationURL: a)
    func pick(_ files: [URL]) -> PhotoSelection? {
        PhotoSelection(finderOutput: files.map(\.path).joined(separator: "\0"))
    }
    check(pick([folder,notes,link]) == nil, "no images: pass through to Quick Look")
    check(pick([a])?.first == a, "Select All in a one-photo folder")
    check(pick([a,folder])?.next(near: a, direction: 1) == a, "only one eligible photo stays scoped")
    check(pick([notes,newline])?.first == newline, "newlines survive Finder transport")
    check(PhotoSelection(finderOutput: "invalid\0" + a.path)?.first == a, "skip a malformed selection entry")
    check(PhotoSelection(finderOutput: "") == nil, "empty Finder reply")
    let raw = (1...1000).map { file("Frame \($0).RAF") }
    for url in raw { try Data().write(to: url) }
    for size in [2, 17, 80, 250, 1000] {
        let input = Array(raw.prefix(size).reversed()) + [folder, notes, link, file("missing.RAF")]
        let group = pick(input)
        check(group?.count == size, "Select All keeps all \(size) RAW paths")
        check(group?.first == raw[0], "natural first for \(size)")
        check(group?.next(near: raw[0], direction: -1) == raw[size-1], "reverse wrap for \(size)")
        check(group?.next(near: raw[size-1], direction: 1) == raw[0], "forward wrap for \(size)")
        check((1..<size).allSatisfy { group?.next(near: raw[$0-1], direction: 1) == raw[$0] }, "all neighbours for \(size)")
    }
    let selected = pick([folder,c,notes,b,a,link,b])!
    check(selected.count == 3 && selected.first == a, "filter mixed items, deduplicate and sort naturally")
    let cache = FolderCache(selection: selected)
    check(try cache.next(near: a, direction: 1) == b, "skip unselected RAW")
    check(try cache.next(near: c, direction: 1) == a, "wrap forward within group")
    check(try cache.next(near: a, direction: -1) == c, "wrap backward within group")
    check(try cache.next(near: notes, direction: 1) == nil, "reject outside current")
    try fm.removeItem(at: b)
    cache.clear()
    check(try cache.next(near: a, direction: 1) == c, "deletion preserves group")
    try fm.removeItem(at: c)
    check(try cache.next(near: a, direction: -1) == a, "one survivor")
    try fm.removeItem(at: a)
    check(try cache.next(near: a, direction: 1) == nil, "empty selection never opens unrelated photos")
    check(cache.scans == 0, "no folder scans for selected photos")
}

// Regression: Finder's selection spans more than the visible icon grid.
do {
    let root = tempFolder.appendingPathComponent("Group stress", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let raw = (1...249).map { root.appendingPathComponent("IMG_\($0).RAF") }
    let folder = root.appendingPathComponent("Album.RAF", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let jpeg = root.appendingPathComponent("IMG_1.JPG")
    let nested = folder.appendingPathComponent("hidden.JPG")
    for f in raw + [jpeg, nested] { try Data([42]).write(to: f) }
    let group = PhotoSelection(finderOutput: ([folder] + raw.reversed()).map(\.path).joined(separator: "\0"))!
    check(group.count == 249, "250 selected items include exactly 249 photos")
    let locked = FolderCache(selection: group)
    var current = group.first
    var valid = true
    var index = 0
    for step in 0..<10_000 {
        let direction = step % 7 < 3 ? -1 : 1
        index = (index + direction + raw.count) % raw.count
        guard let next = try locked.next(near: current, direction: direction),
              next == raw[index] else { valid = false; break }
        current = next
    }
    check(valid && locked.scans == 0, "10k direction changes preserve selection and order")
    for value in [5, 0, 4, 1, 3] {
        try XMPRating.write(value, for: raw[0])
        try XMPRating.write(5-value, for: jpeg)
        check(XMPRating.read(for: raw[0]) == value && XMPRating.read(for: jpeg) == 5-value,
              "independent companion ratings after group edits")
    }
    let target = try PhotoTrashTarget(raw[0])
    try fm.moveItem(at: raw[0], to: root.appendingPathComponent("moved.RAF"))
    try fm.createSymbolicLink(at: raw[0], withDestinationURL: jpeg)
    check((try? target.validate()) == nil, "reject replacement by companion symlink")
    check(try locked.next(near: raw.last!, direction: 1) == raw[1], "wrap skips replacement symlink")
    try fm.removeItem(at: raw[1])
    try fm.createDirectory(at: raw[1], withIntermediateDirectories: false)
    check(try locked.next(near: raw.last!, direction: 1) == raw[2], "skip directory substituted during viewing")
    check(try Data(contentsOf: jpeg) == Data([42]), "companion bytes preserved")
    check(try Data(contentsOf: nested) == Data([42]), "nested photo unchanged")
}

func path(_ name: String) -> String { tempFolder.appendingPathComponent(name).path }
func create(_ name: String) { precondition(fm.createFile(atPath: path(name), contents: Data())) }
let cache = FolderCache()
func neighbour(_ name: String, _ direction: Int) throws -> String? {
    try cache.next(near: tempFolder.appendingPathComponent(name), direction: direction)?.lastPathComponent
}

check(try neighbour("IMG_1.CR3", 1) == nil, "empty folder is safe")
for name in ["IMG_1.CR3", "IMG_2.CR3", "IMG_10.CR3", "IMG_1.xmp", "IMG_1.CR3.xmp", "notes.txt", ".hidden.jpg"] { create(name) }
try fm.createDirectory(at: tempFolder.appendingPathComponent("folder.jpg"), withIntermediateDirectories: true)
try fm.createDirectory(at: tempFolder.appendingPathComponent("Package.jpg/Contents"), withIntermediateDirectories: true)
try fm.createSymbolicLink(atPath: path("link.jpg"), withDestinationPath: path("IMG_1.CR3"))
create("flagged.jpg")
check(chflags(path("flagged.jpg"), UInt32(UF_HIDDEN)) == 0, "set UF_HIDDEN")

let scansBefore = cache.scans
check(try neighbour("IMG_1.CR3", 1) == "IMG_2.CR3", "cache forward")
check(cache.cachedCount == 3, "only regular visible photos cached (no xmp, dirs, packages, symlinks, hidden)")
check(try neighbour("IMG_2.CR3", 1) == "IMG_10.CR3", "cache natural order")
check(try neighbour("IMG_10.CR3", 1) == "IMG_1.CR3", "cache wrap forward")
check(try neighbour("IMG_1.CR3", -1) == "IMG_10.CR3", "cache wrap backward")
check(cache.scans == scansBefore + 1, "repeated arrows reuse the cache")
check(try neighbour("missing.jpg", 1) == nil, "missing current item")
check(try neighbour("IMG_1.xmp", 1) == nil, "sidecar is never a current photo")

// Directory mutation is seen immediately (no stale names after add/delete/rename).
create("IMG_3.CR3")
check(try neighbour("IMG_2.CR3", 1) == "IMG_3.CR3", "new file seen")
try fm.removeItem(atPath: path("IMG_3.CR3"))
check(try neighbour("IMG_2.CR3", 1) == "IMG_10.CR3", "deleted file skipped")
try fm.moveItem(atPath: path("IMG_10.CR3"), toPath: path("IMG_0.CR3"))
check(try neighbour("IMG_2.CR3", 1) == "IMG_0.CR3", "renamed file wraps to new first")
check(try neighbour("IMG_0.CR3", -1) == "IMG_2.CR3", "renamed file backward wrap")
try fm.moveItem(atPath: path("IMG_0.CR3"), toPath: path("IMG_10.CR3"))

// Unicode and mixed case; decomposed and composed names compare equal.
create("Été 1.JPG"); create("été 2.jpg")
check(try neighbour("IMG_10.CR3", 1) == "Été 1.JPG", "unicode ordering after IMG")
check(try neighbour("Été 1.JPG", 1) == "été 2.jpg", "mixed case unicode")
let decomposed = "e\u{301}te\u{301} 2.jpg"
check(try neighbour(decomposed, -1) == "Été 1.JPG", "NFD selection matches NFC name")
try fm.removeItem(atPath: path("Été 1.JPG")); try fm.removeItem(atPath: path("été 2.jpg"))

// Long filename (255 UTF-8 bytes).
let long = String(repeating: "L", count: 251) + ".jpg"
create(long)
check(try neighbour("IMG_10.CR3", 1) == long, "long filename")
try fm.removeItem(atPath: path(long))

// Cache release and limits.
cache.clear()
check(cache.cachedCount == 0, "clear releases names")
check(FolderCache.cost(of: "IMG_1.CR3") == MemoryLayout<String>.stride, "short names are stored inline")
check(FolderCache.cost(of: String(repeating: "x", count: 40)) > MemoryLayout<String>.stride, "long names count heap storage")

// Read-only folder still navigates; unreadable folder throws (no crash).
let readOnly = tempFolder.appendingPathComponent("ro")
try fm.createDirectory(at: readOnly, withIntermediateDirectories: true)
for name in ["a.jpg", "b.jpg"] { precondition(fm.createFile(atPath: readOnly.appendingPathComponent(name).path, contents: Data())) }
check(chmod(readOnly.path, 0o555) == 0, "make read-only")
check(try cache.next(near: readOnly.appendingPathComponent("b.jpg"), direction: 1)?.lastPathComponent == "a.jpg", "read-only folder")
check(chmod(readOnly.path, 0o000) == 0, "make unreadable")
var threw = false
do { _ = try FolderCache().next(near: readOnly.appendingPathComponent("a.jpg"), direction: 1) } catch { threw = true }
check(threw || getuid() == 0, "unreadable folder reports an error")
_ = chmod(readOnly.path, 0o755)
var missingThrew = false
do { _ = try cache.next(near: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/a.jpg"), direction: 1) } catch { missingThrew = true }
check(missingThrew, "unavailable folder or volume reports an error instead of navigating")

// Large folders: cached up to the bound, streaming beyond it; same results.
let large = tempFolder.appendingPathComponent("large")
try fm.createDirectory(at: large, withIntermediateDirectories: true)
for i in 1...3000 { precondition(fm.createFile(atPath: large.appendingPathComponent("IMG_\(i).CR3").path, contents: nil)) }
let big = FolderCache()
func bigNext(_ i: Int, _ d: Int) throws -> String? { try big.next(near: large.appendingPathComponent("IMG_\(i).CR3"), direction: d)?.lastPathComponent }
check(try bigNext(3000, 1) == "IMG_1.CR3", "large wrap forward")
check(try bigNext(1, -1) == "IMG_3000.CR3", "large wrap backward")
check(try bigNext(999, 1) == "IMG_1000.CR3", "large forward across digit boundary")
check(try bigNext(1000, -1) == "IMG_999.CR3", "large backward across digit boundary")
check(big.cachedCount == 3000 && big.scans == 1, "large folder cached once")
let start = ProcessInfo.processInfo.systemUptime
for i in 1...200 { _ = try bigNext(i, 1) }
let perArrow = (ProcessInfo.processInfo.systemUptime - start) / 200 * 1000
check(perArrow < 20, "cached large-folder navigation is fast (\(String(format: "%.2f", perArrow)) ms)")
print(String(format: "info: 3000-photo cached neighbour lookup %.2f ms per arrow", perArrow))

// Beyond the bound the cache retains nothing and streams; results are identical.
let bounded = FolderCache(maxNames: 1000)
check(try bounded.next(near: large.appendingPathComponent("IMG_3000.CR3"), direction: 1)?.lastPathComponent == "IMG_1.CR3", "streaming wrap forward")
check(try bounded.next(near: large.appendingPathComponent("IMG_1.CR3"), direction: -1)?.lastPathComponent == "IMG_3000.CR3", "streaming wrap backward")
check(try bounded.next(near: large.appendingPathComponent("IMG_1500.CR3"), direction: 1)?.lastPathComponent == "IMG_1501.CR3", "streaming forward")
check(bounded.cachedCount == 0 && bounded.isStreaming, "over-limit folder keeps no names")
let costBounded = FolderCache(maxCost: 1024)
_ = try costBounded.next(near: large.appendingPathComponent("IMG_5.CR3"), direction: 1)
check(costBounded.cachedCount == 0 && costBounded.isStreaming, "byte budget enforced")

// Finder and viewer share the same format filter and folder order.
let mixed = tempFolder.appendingPathComponent("mixed")
try fm.createDirectory(at: mixed, withIntermediateDirectories: true)
let sequence = ["A.ARW", "A.JPG", "B.RAF", "C.dng", "D.NEF", "E.JpEg", "F.heic", "G.png"]
for name in sequence + ["D.xmp", "A.JPG.xmp", "H.mov"] {
    precondition(fm.createFile(atPath: mixed.appendingPathComponent(name).path, contents: Data()))
}
for cache in [FolderCache(), FolderCache(maxNames: 1)] {
    for (i, name) in sequence.enumerated() {
        let file = mixed.appendingPathComponent(name)
        try PhotoTrashTarget(file).validate()
        for d in [-1, 1] {
            let expected = sequence[(i + d + sequence.count) % sequence.count]
            check(try cache.next(near: file, direction: d)?.lastPathComponent == expected, "mixed folder \(name) to \(expected)")
        }
    }
}
// Each supported extension must appear once and be a valid trash target.
let formats = tempFolder.appendingPathComponent("all-formats")
try fm.createDirectory(at: formats, withIntermediateDirectories: true)
for ext in PhotoNavigation.extensions {
    let file = formats.appendingPathComponent("frame." + ext.uppercased())
    try Data().write(to: file)
    check((try? PhotoTrashTarget(file)) != nil, "trash target " + ext)
}
var foundFormats = Set<String>()
try FolderCache.forEachPhoto(in: formats.path) { name in
    foundFormats.insert((name as NSString).pathExtension.lowercased())
}
check(foundFormats == PhotoNavigation.extensions, "folder includes every supported extension")
let broken = formats.appendingPathComponent("frame.JPG")
check(ViewerImages.decode(broken, maxPixel: 256, develop: false) == nil, "empty JPEG has no preview")
let pairRAW = mixed.appendingPathComponent("A.ARW")
let pairJPG = mixed.appendingPathComponent("A.JPG")
try fm.removeItem(at: mixed.appendingPathComponent("A.JPG.xmp"))
try XMPRating.write(5, for: pairRAW)
try XMPRating.write(2, for: pairJPG)
check(XMPRating.read(for: pairRAW) == 5 && XMPRating.read(for: pairJPG) == 2, "independent pair ratings")
XMPRating.hideSidecars(inFolder: mixed, isPhoto: PhotoNavigation.isPhotoName)
check(XMPRating.isHidden(XMPRating.sidecarURL(for: pairJPG)), "JPEG rating hidden")
try fm.removeItem(at: pairJPG)
check(fm.fileExists(atPath: pairRAW.path) && XMPRating.read(for: pairRAW) == 5, "RAW survives JPEG removal")

// Exercise the actual viewer decoder, including thumbnail scaling.
let fixture = URL(fileURLWithPath: "Resources/AppIcon.png")
let source = CGImageSourceCreateWithURL(fixture as CFURL, nil)!
let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil)!
for (ext, type) in [("JPEG", "public.jpeg"), ("png", "public.png"), ("tif", "public.tiff")] {
    let file = mixed.appendingPathComponent("image." + ext)
    let output = CGImageDestinationCreateWithURL(file as CFURL, type as CFString, 1, nil)!
    CGImageDestinationAddImage(output, pixels, nil)
    precondition(CGImageDestinationFinalize(output))
    let result = ViewerImages.decode(file, maxPixel: 256, develop: false)
    check(result?.image.width == 256 && result?.histogram != nil, "decode and histogram " + ext)
}

// Rapid navigation without a WindowServer. Drain every callback before
// inspecting the cache, including cancelled and coalesced requests.
let previews = ViewerImages(maxPixel: 128)
let frames = ["image.JPEG", "image.png", "image.tif"].map { mixed.appendingPathComponent($0) }
let pending = DispatchGroup()
for i in 0..<120 {
    let frame = frames[i % frames.count]
    previews.keep([frame])
    pending.enter()
    previews.load(frame) { _ in pending.leave() }
}
check(pending.wait(timeout: .now() + 10) == .success, "all rapid preview requests completed")
check(previews.cached(frames[2])?.image.width == 128, "last frame retained")
check(frames.dropLast().allSatisfy { previews.cached($0) == nil }, "earlier frames evicted")
previews.clear()
check(frames.allSatisfy { previews.cached($0) == nil }, "no stale preview after clearing")
let retryFrame = mixed.appendingPathComponent("retry.jpg")
previews.keep([retryFrame])
func requestPreview(_ file: URL) -> Bool {
    let done = DispatchSemaphore(value: 0)
    previews.load(file) { _ in done.signal() }
    return done.wait(timeout: .now() + 5) == .success
}
check(requestPreview(retryFrame) && previews.cached(retryFrame) == nil, "missing preview completes without caching")
try Data([0xff, 0xd8, 0xff]).write(to: retryFrame)
check(requestPreview(retryFrame) && previews.cached(retryFrame) == nil, "truncated JPEG does not poison cache")
try Data(contentsOf: frames[0]).write(to: retryFrame)
check(requestPreview(retryFrame) && previews.cached(retryFrame) != nil, "repaired JPEG loads at same path")

// MARK: XMP ratings (Lightroom / Bridge / Capture One sidecars)
let lightroomXMP = """
<x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000 1.000000, 0000/00/00-00:00:00        ">
 <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  <rdf:Description rdf:about=""
    xmlns:xmp="http://ns.adobe.com/xap/1.0/"
    xmlns:dc="http://purl.org/dc/elements/1.1/"
    xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
    xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/"
    xmlns:stEvt="http://ns.adobe.com/xap/1.0/sType/ResourceEvent#"
   xmp:ModifyDate="2026-01-02T10:11:12+02:00"
   xmp:Rating="2"
   xmp:Label="Red"
   crs:Version="17.0"
   crs:Exposure2012="+0.35"
   crs:Temperature="5400"
   crs:HasSettings="True">
   <dc:subject>
    <rdf:Bag>
     <rdf:li>portrait</rdf:li>
     <rdf:li>студия</rdf:li>
    </rdf:Bag>
   </dc:subject>
   <xmpMM:History>
    <rdf:Seq>
     <rdf:li stEvt:action="saved" stEvt:softwareAgent="Adobe Photoshop Lightroom Classic 14.0 (Macintosh)" stEvt:when="2026-01-02T10:11:12+02:00"/>
    </rdf:Seq>
   </xmpMM:History>
  </rdf:Description>
 </rdf:RDF>
</x:xmpmeta>
"""
check(XMPRating.rating(inXMP: lightroomXMP) == 2, "read Lightroom rating")
let lr5 = try XMPRating.updating(lightroomXMP, rating: 5)
check(XMPRating.rating(inXMP: lr5) == 5, "update Lightroom rating")
check(lr5 == lightroomXMP.replacingOccurrences(of: "xmp:Rating=\"2\"", with: "xmp:Rating=\"5\""), "only the rating changes; develop settings, keywords and history are byte-identical")
check(XMPRating.rating(inXMP: try XMPRating.updating(lightroomXMP, rating: 0)) == 0, "reset to 0")

let noRating = lightroomXMP.replacingOccurrences(of: "   xmp:Rating=\"2\"\n", with: "")
let added = try XMPRating.updating(noRating, rating: 4)
check(XMPRating.rating(inXMP: added) == 4, "add rating to existing sidecar")
check(added.contains("crs:Exposure2012=\"+0.35\"") && added.contains("<rdf:li>студия</rdf:li>"), "existing content kept when adding")

let captureOne = """
<?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
<x:xmpmeta xmlns:x="adobe:ns:meta/">
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
<rdf:Description rdf:about="" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" photoshop:Urgency="0"/>
</rdf:RDF>
</x:xmpmeta>
<?xpacket end="w"?>
"""
let c1 = try XMPRating.updating(captureOne, rating: 3)
check(XMPRating.rating(inXMP: c1) == 3 && c1.contains("xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\""), "add namespace and rating to self-closing description")
check(c1.hasPrefix("<?xpacket begin=") && c1.hasSuffix("<?xpacket end=\"w\"?>"), "xpacket wrapper kept")

let elementForm = """
<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
<rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"><xmp:Rating>1</xmp:Rating></rdf:Description>
</rdf:RDF></x:xmpmeta>
"""
check(XMPRating.rating(inXMP: elementForm) == 1, "read element form")
check(XMPRating.rating(inXMP: try XMPRating.updating(elementForm, rating: 4)) == 4, "update element form")

let xapPrefix = lightroomXMP.replacingOccurrences(of: "xmlns:xmp=", with: "xmlns:xap=").replacingOccurrences(of: "xmp:", with: "xap:")
check(XMPRating.rating(inXMP: xapPrefix) == 2, "read legacy xap prefix")
check(XMPRating.rating(inXMP: try XMPRating.updating(xapPrefix, rating: 3)) == 3, "update legacy xap prefix")

let fresh = try XMPRating.updating(nil, rating: 5)
check(XMPRating.rating(inXMP: fresh) == 5, "new sidecar")
for bad in [-1, 6, 99] {
    var threwInvalid = false
    do { _ = try XMPRating.updating(lightroomXMP, rating: bad) } catch { threwInvalid = (error as? XMPRating.Failure) == .invalidRating }
    check(threwInvalid, "reject rating \(bad)")
}
var threwBroken = false
do { _ = try XMPRating.updating("<x:xmpmeta><rdf:Description xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmp:Rating=\"2\"", rating: 3) } catch { threwBroken = true }
check(threwBroken, "malformed sidecar is never rewritten")
var threwNoDescription = false
do { _ = try XMPRating.updating("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"/>", rating: 3) } catch { threwNoDescription = (error as? XMPRating.Failure) == .noDescription }
check(threwNoDescription, "sidecar without rdf:Description is not touched")

// File round trip next to a RAW.
let ratingFolder = tempFolder.appendingPathComponent("ratings")
try fm.createDirectory(at: ratingFolder, withIntermediateDirectories: true)
let raw = ratingFolder.appendingPathComponent("DSC_0001.ARW")
precondition(fm.createFile(atPath: raw.path, contents: Data()))
check(XMPRating.sidecarURL(for: raw).lastPathComponent == "DSC_0001.xmp", "Adobe sidecar naming")
check(XMPRating.read(for: raw) == 0, "unrated by default")
try XMPRating.write(3, for: raw)
check(XMPRating.read(for: raw) == 3, "write then read")
try Data(lightroomXMP.utf8).write(to: XMPRating.sidecarURL(for: raw))
check(XMPRating.read(for: raw) == 2, "reads Lightroom sidecar")
try XMPRating.write(4, for: raw)
let afterWrite = try String(contentsOf: XMPRating.sidecarURL(for: raw), encoding: .utf8)
check(afterWrite == lightroomXMP.replacingOccurrences(of: "xmp:Rating=\"2\"", with: "xmp:Rating=\"4\""), "file write preserves Lightroom sidecar")
try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: XMPRating.sidecarURL(for: raw))
var threwUnreadable = false
do { try XMPRating.write(1, for: raw) } catch { threwUnreadable = true }
check(try threwUnreadable && Data(contentsOf: XMPRating.sidecarURL(for: raw)) == Data([0xFF, 0xFE, 0x00, 0xD8]), "undecodable sidecar left untouched")

// Hidden sidecars: same name and folder (so other apps pair them), Finder flag set,
// flag kept across rewrites, and the photo list never shows them.
let hiddenRaw = ratingFolder.appendingPathComponent("DSC_0002.ARW")
precondition(fm.createFile(atPath: hiddenRaw.path, contents: Data()))
let hiddenSidecar = XMPRating.sidecarURL(for: hiddenRaw)
try XMPRating.write(5, for: hiddenRaw, hide: true)
check(XMPRating.isHidden(hiddenSidecar), "new sidecar hidden in Finder")
check(hiddenSidecar.lastPathComponent == "DSC_0002.xmp", "hidden sidecar keeps Adobe name")
check(XMPRating.read(for: hiddenRaw) == 5, "hidden sidecar still read")
try XMPRating.write(2, for: hiddenRaw, hide: true)
check(XMPRating.isHidden(hiddenSidecar) && XMPRating.read(for: hiddenRaw) == 2, "flag survives atomic rewrite")
try XMPRating.write(0, for: hiddenRaw, hide: true)
check(XMPRating.isHidden(hiddenSidecar) && XMPRating.read(for: hiddenRaw) == 0, "reset keeps sidecar hidden")
let visibleRaw = ratingFolder.appendingPathComponent("DSC_0003.ARW")
precondition(fm.createFile(atPath: visibleRaw.path, contents: Data()))
try XMPRating.write(1, for: visibleRaw, hide: false)
check(!XMPRating.isHidden(XMPRating.sidecarURL(for: visibleRaw)), "hide off leaves sidecar visible")
check(try hiddenRaw.checkResourceIsReachable() && !XMPRating.isHidden(hiddenRaw), "RAW itself never flagged")

// Shooting info formatting.
check(ShotInfo.formatShutter(0.004) == "1/250", "shutter 1/250")
check(ShotInfo.formatShutter(0.008) == "1/125", "shutter 1/125")
check(ShotInfo.formatShutter(0.5) == "1/2", "shutter 1/2")
check(ShotInfo.formatShutter(0.8) == "0.8\"", "shutter 0.8 s")
check(ShotInfo.formatShutter(0.6) == "0.6\"" && ShotInfo.formatShutter(0.4) == "0.4\"", "shutter 0.6 s and 0.4 s")
check(ShotInfo.formatShutter(1.0 / 3) == "1/3" && ShotInfo.formatShutter(0.3) == "1/3", "shutter 1/3")
check(ShotInfo.formatShutter(1) == "1\"", "shutter 1 s")
check(ShotInfo.formatShutter(2) == "2\"", "shutter 2 s")
check(ShotInfo.formatShutter(0) == nil && ShotInfo.formatShutter(.nan) == nil, "bad shutter hidden")
check(ShotInfo.formatAperture(2.8) == "f/2.8" && ShotInfo.formatAperture(2) == "f/2", "aperture")
check(ShotInfo.formatAperture(1.779999971) == "f/1.8" && ShotInfo.formatAperture(14) == "f/14", "aperture rounding")
check(ShotInfo.formatNikonMode("AUTO1       ") == "Auto 1", "Nikon WB mode")
check(ShotInfo.formatNikonMode("   ") == nil, "blank Nikon WB hidden")
let exifOnly = ShotInfo(properties: ["{Exif}": ["ExposureTime": 0.004, "FNumber": 2.8, "ISOSpeedRatings": [400], "WhiteBalance": 0]])
check(exifOnly == ShotInfo(shutter: "1/250", aperture: "f/2.8", iso: "ISO 400", whiteBalance: "Auto"), "EXIF parsing")
check(exifOnly.exposureLine == "1/250   f/2.8   ISO 400" && exifOnly.whiteBalanceLine == "WB Auto", "info lines")
let cr3Like = ShotInfo(properties: ["{Exif}": ["ISOSpeed": 100, "WhiteBalance": 1], "{MakerCanon}": ["WhiteBalanceIndex": 9]])
check(cr3Like.iso == "ISO 100" && cr3Like.whiteBalance == "Kelvin", "CR3 ISO fallback and Canon preset")
check(ShotInfo(properties: ["{Exif}": ["WhiteBalance": 5]]).whiteBalanceLine == nil, "unknown WB hidden")
check(ShotInfo(properties: [:]).exposureLine.isEmpty, "no EXIF, empty line")

// Histogram counting.
let grey = Histogram(rgbx: [UInt8](repeating: 128, count: 4 * 100))
check(grey.red[32] == 1 && grey.red.reduce(0, +) == 1, "mid grey lands in one bin")
let clipped = Histogram(rgbx: [UInt8](repeating: 255, count: 4 * 90) + [UInt8](repeating: 100, count: 4 * 10))
check(clipped.green[63] == 1 && clipped.green[25] == 1, "clipping spike capped, inner peak full height")
check(clipped.red.count == Histogram.bins && clipped.blue.allSatisfy { $0 >= 0 && $0 <= 1 }, "bins normalised")

// Kelvin formatting.
check(ShotInfo.roundKelvin(5841.3) == 5850 && ShotInfo.roundKelvin(4859) == 4850, "kelvin rounded to 50 K")
check(ShotInfo.roundKelvin(.nan) == nil && ShotInfo.roundKelvin(0) == nil && ShotInfo.roundKelvin(90000) == nil, "implausible kelvin hidden")
check(ShotInfo(whiteBalance: "Manual", kelvin: 5850).whiteBalanceLine == "WB 5850 K", "kelvin replaces Manual")
check(ShotInfo(whiteBalance: "Auto", kelvin: 6350).whiteBalanceLine == "WB 6350 K · Auto", "kelvin with Auto")
check(ShotInfo(whiteBalance: "Daylight", kelvin: 5200).whiteBalanceLine == "WB 5200 K · Daylight", "kelvin with preset")
check(ShotInfo(kelvin: 4900).whiteBalanceLine == "WB 4900 K", "kelvin only")
check(ShotInfo(whiteBalance: "Manual").whiteBalanceLine == "WB Manual", "Manual until kelvin known")
check(ShotInfo.asShotKelvin(ratingFolder.appendingPathComponent("DSC_0001.ARW")) == nil, "empty file gives no kelvin")

// Folder-wide hiding: every sidecar of a photo, none of the others.
let hideFolder = tempFolder.appendingPathComponent("hide")
try fm.createDirectory(at: hideFolder, withIntermediateDirectories: true)
for name in ["A.ARW", "A.xmp", "b.nef", "B.XMP", "C.DNG", "C.xmp", "notes.xmp", "D.txt", "D.xmp", "E.cr3"] {
    precondition(fm.createFile(atPath: hideFolder.appendingPathComponent(name).path, contents: Data("x".utf8)))
}
let adobeDate = try fm.attributesOfItem(atPath: hideFolder.appendingPathComponent("A.xmp").path)[.modificationDate] as? Date
let hiddenCount = XMPRating.hideSidecars(inFolder: hideFolder) { PhotoNavigation.isPhotoName($0) }
check(hiddenCount == 3, "three photo sidecars hidden")
check(["A.xmp", "B.XMP", "C.xmp"].allSatisfy { XMPRating.isHidden(hideFolder.appendingPathComponent($0)) }, "sidecars of ARW, NEF, DNG hidden (any case)")
check(!XMPRating.isHidden(hideFolder.appendingPathComponent("notes.xmp")) && !XMPRating.isHidden(hideFolder.appendingPathComponent("D.xmp")), "unrelated XMP left visible")
check(["A.ARW", "b.nef", "E.cr3"].allSatisfy { !XMPRating.isHidden(hideFolder.appendingPathComponent($0)) }, "photos never hidden")
check(try String(contentsOf: hideFolder.appendingPathComponent("A.xmp"), encoding: .utf8) == "x", "hiding keeps content")
check(try fm.attributesOfItem(atPath: hideFolder.appendingPathComponent("A.xmp").path)[.modificationDate] as? Date == adobeDate, "hiding keeps modification date")
check(XMPRating.hideSidecars(inFolder: hideFolder) { PhotoNavigation.isPhotoName($0) } == 0, "second pass changes nothing")
check(XMPRating.hideSidecars(inFolder: hideFolder.appendingPathComponent("missing")) { _ in true } == 0, "missing folder is harmless")

// MARK: Deletion target safety; no Trash writes
let deleteFolder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: deleteFolder, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: deleteFolder) }
let deletePhoto = deleteFolder.appendingPathComponent("photo.RAF")
try Data([1]).write(to: deletePhoto)
let deleteTarget = try PhotoTrashTarget(deletePhoto)
check((try? deleteTarget.validate()) != nil, "unchanged deletion target accepted")
try fm.moveItem(at: deletePhoto, to: deleteFolder.appendingPathComponent("original.RAF"))
try Data([2]).write(to: deletePhoto)
check((try? deleteTarget.validate()) == nil, "replacement at same path rejected")
try fm.removeItem(at: deletePhoto)
check((try? deleteTarget.validate()) == nil, "missing deletion target rejected")
try fm.createSymbolicLink(at: deletePhoto, withDestinationURL: deleteFolder.appendingPathComponent("original.RAF"))
check((try? PhotoTrashTarget(deletePhoto)) == nil, "image symlink rejected")
let imageDirectory = deleteFolder.appendingPathComponent("folder.jpg")
try fm.createDirectory(at: imageDirectory, withIntermediateDirectories: false)
check((try? PhotoTrashTarget(imageDirectory)) == nil, "directory with image suffix rejected")
let textFile = deleteFolder.appendingPathComponent("notes.txt")
try Data([3]).write(to: textFile)
check((try? PhotoTrashTarget(textFile)) == nil, "non-image file rejected")

print("\(passed) checks passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
