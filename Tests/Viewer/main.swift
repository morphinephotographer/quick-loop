import AppKit
import ImageIO

// Run in a separate process. Use only generated fixtures and an isolated
// destination in the temporary directory, never the user's real Trash.
@MainActor func runViewerTests() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try fm.createDirectory(at: bin, withIntermediateDirectories: false)
    var count = 0
    func expect(_ label: String, _ condition: @autoclosure () -> Bool) {
        guard condition() else { fatalError("Failed: " + label) }
        count += 1
    }
    func waitFor(_ label: String, _ ready: () -> Bool) {
        let end = ProcessInfo.processInfo.systemUptime + 5
        while !ready() && ProcessInfo.processInfo.systemUptime < end {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        expect(label, ready())
    }
    _ = NSApplication.shared
    UserDefaults.standard.register(defaults: [PhotoDeletion.skipConfirmationKey: true, "hideSidecars": false])
    let fixture = URL(fileURLWithPath: "Resources/AppIcon.png")
    let source = CGImageSourceCreateWithURL(fixture as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let files = ["Кадр 1.JPG", "Кадр 1.png", "Кадр 2.tif", "Кадр 10.JPEG"].map { root.appendingPathComponent($0) }
    for (file, type) in zip(files, ["public.jpeg","public.png","public.tiff","public.jpeg"]) {
        let out = CGImageDestinationCreateWithURL(file as CFURL, type as CFString, 1, nil)!
        CGImageDestinationAddImage(out, image, nil)
        expect("encode " + type, CGImageDestinationFinalize(out))
    }
    let damaged = root.appendingPathComponent("Кадр 11.jpg")
    try Data([255,216,255]).write(to: damaged)
    try XMPRating.write(3, for: files[0])
    var closed = false
    var synced: URL?
    guard let viewer = ViewerController(file: files[0], onClose: { _, _ in closed = true },
        syncFinder: { synced = $0 }, trash: { target in
            try target.validate()
            guard target.url.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else {
                throw CocoaError(.fileWriteNoPermission)
            }
            try FileManager.default.moveItem(at: target.url, to: bin.appendingPathComponent(target.url.lastPathComponent))
        }) else {
        expect("no display", NSScreen.screens.isEmpty)
        print("No-display guard passed. Window tests require a graphical session.")
        return
    }
    func key(_ code: UInt16, _ text: String = "", repeated: Bool = false, mods: NSEvent.ModifierFlags = []) -> Bool {
        viewer.handle(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
            windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: repeated, keyCode: code)!)
    }
    viewer.present()
    expect("Delete before first preview", key(51) && !viewer.isDeleting)
    for n in [1,5,0,2,4] { expect("rate while loading", key(18,String(n))) }
    waitFor("first preview and pending edits") { viewer.displayedURL == files[0] && !viewer.hasPendingRating }
    expect("latest rating wins", viewer.displayedRating == 4 && XMPRating.read(for: files[0]) == 4)
    expect("held Delete", key(51,repeated:true) && !viewer.isDeleting)
    expect("modified Delete", !key(117,mods:.command) && !viewer.isDeleting)
    expect("backward wrap", key(123))
    waitFor("damaged file") { viewer.current == damaged }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    expect("no stale preview", viewer.displayedURL == nil)
    expect("no deletion without preview", key(117) && !viewer.isDeleting)
    try fm.removeItem(at: damaged)
    expect("forward wrap", key(124))
    waitFor("first again") { viewer.displayedURL == files[0] }
    for i in [1,2,3,0,3,2,1] {
        let code: UInt16 = (i == 3 && viewer.current == files[0]) || (i < 3 && viewer.current == files[i+1]) ? 126 : 125
        expect("arrow to " + files[i].lastPathComponent, key(code))
        waitFor("display " + files[i].lastPathComponent) { viewer.displayedURL == files[i] }
    }
    expect("rate PNG", key(19,"2"))
    expect("trash PNG", key(51) && viewer.isDeleting)
    expect("ignore arrows while deleting", key(124) && viewer.current == files[1])
    waitFor("advance after trash") { viewer.displayedURL == files[2] && synced == files[2] }
    expect("PNG moved", fm.fileExists(atPath: bin.appendingPathComponent(files[1].lastPathComponent).path))
    expect("preserve both ratings", XMPRating.read(for: files[1]) == 2 && XMPRating.read(for: files[0]) == 4)
    for i in [3,0] {
        expect("forward delete", key(117))
        waitFor("next surviving photo") { viewer.displayedURL == files[i] }
    }
    expect("delete last photo", key(51))
    waitFor("last photo closes window") { closed }
    expect("exactly four files", (try? fm.contentsOfDirectory(atPath: bin.path).count) == 4)
    print("Viewer: \(count) checks passed")
}
try runViewerTests()
