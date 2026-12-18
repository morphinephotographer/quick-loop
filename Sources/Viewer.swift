import AppKit
import ImageIO
import QuartzCore

// MARK: - Image loading

struct ImageBox: @unchecked Sendable {
    let image: CGImage
    let developed: Bool
    var info = ShotInfo()
    var histogram: Histogram?
}

// Decodes screen-sized images off the main thread. The camera's embedded JPEG
// preview is used first (fast); a developed RAW at screen size is produced only
// on request, when the embedded preview is clearly smaller than the screen.
final class ViewerImages: @unchecked Sendable {
    private let queue = DispatchQueue(label: "quickloop.viewer.decode", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var cache: [String: ImageBox] = [:]
    private var waiting: [String: [@Sendable (ImageBox?) -> Void]] = [:]
    private var wanted: Set<String> = []
    let maxPixel: Int

    init(maxPixel: Int) { self.maxPixel = maxPixel }

    // Shooting data and the histogram are computed here, on the decode queue,
    // so arrows to a prefetched photo show everything at once.
    static func decode(_ url: URL, maxPixel: Int, develop: Bool) -> ImageBox? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              var box = decodeImage(source, maxPixel: maxPixel, develop: develop || !PhotoNavigation.isRAW(url)) else { return nil }
        box.info = ShotInfo.read(source)
        box.histogram = Histogram(image: box.image)
        return box
    }

    private static func decodeImage(_ source: CGImageSource, maxPixel: Int, develop: Bool) -> ImageBox? {
        if !develop, let embedded = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceCreateThumbnailFromImageAlways: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
           max(embedded.width, embedded.height) >= 1000 {
            return ImageBox(image: embedded, developed: false)
        }
        guard let developed = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            // Formats macOS cannot develop (for example some Phase One files):
            // fall back to whatever preview the file carries.
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true] as CFDictionary).map { ImageBox(image: $0, developed: false) }
        }
        return ImageBox(image: developed, developed: true)
    }

    func cached(_ url: URL) -> ImageBox? {
        lock.lock(); defer { lock.unlock() }
        return cache[url.path]
    }

    // Only these files stay cached; queued work for anything else is skipped.
    func keep(_ urls: [URL]) {
        lock.lock()
        wanted = Set(urls.map(\.path))
        cache = cache.filter { wanted.contains($0.key) }
        lock.unlock()
    }

    func load(_ url: URL, develop: Bool = false, completion: @escaping @Sendable (ImageBox?) -> Void) {
        let key = url.path + (develop ? "#developed" : "")
        lock.lock()
        if !develop, let hit = cache[url.path] { lock.unlock(); completion(hit); return }
        if waiting[key] != nil { waiting[key]!.append(completion); lock.unlock(); return }
        waiting[key] = [completion]
        lock.unlock()
        queue.async { [self] in
            lock.lock()
            // Detach cancelled callbacks before a new request can join them.
            guard wanted.contains(url.path) else {
                let cancelled = waiting.removeValue(forKey: key) ?? []
                lock.unlock()
                cancelled.forEach { $0(nil) }
                return
            }
            lock.unlock()
            let box = autoreleasepool { Self.decode(url, maxPixel: maxPixel, develop: develop) }
            lock.lock()
            if let box, wanted.contains(url.path) { cache[url.path] = box }
            let callbacks = waiting.removeValue(forKey: key) ?? []
            lock.unlock()
            callbacks.forEach { $0(box) }
        }
    }

    func clear() {
        lock.lock(); cache = [:]; wanted = []; lock.unlock()
    }
}

// MARK: - Background side work

// Serial background work where only the newest request matters: when the user
// flips quickly, requests for photos already left behind are skipped.
final class LatestWork: @unchecked Sendable {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var latest: String?

    init(label: String) { queue = DispatchQueue(label: label, qos: .utility) }

    func run(key: String, _ work: @escaping @Sendable () -> Void) {
        lock.lock(); latest = key; lock.unlock()
        queue.async { [self] in
            lock.lock(); let go = latest == key; lock.unlock()
            if go { autoreleasepool { work() } }
        }
    }
}

// Hides the sidecars of a folder once per folder state: the scan reruns only
// when the folder's modification date changes (a new or rewritten sidecar).
final class SidecarHider: @unchecked Sendable {
    private let queue = DispatchQueue(label: "quickloop.viewer.sidecars", qos: .utility)
    private let lock = NSLock()
    private var done: [String: Date] = [:]

    func hide(in folder: URL) {
        queue.async { [self] in
            let modified = (try? FileManager.default.attributesOfItem(atPath: folder.path)[.modificationDate]) as? Date
            lock.lock(); let skip = modified != nil && done[folder.path] == modified; lock.unlock()
            guard !skip else { return }
            XMPRating.hideSidecars(inFolder: folder) { PhotoNavigation.isPhotoName($0) }
            lock.lock(); done[folder.path] = modified; lock.unlock()
        }
    }
}

// MARK: - Star rating control

@MainActor final class StarRatingView: NSView {
    var onRate: ((Int) -> Void)?
    private var buttons: [NSButton] = []
    private let message = NSTextField(labelWithString: "")
    private(set) var rating = 0
    private var messageTimer: Timer?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = OverlayStyle.background
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        message.font = .systemFont(ofSize: 11)
        message.textColor = OverlayStyle.secondaryText
        message.isHidden = true
        stack.addArrangedSubview(message)
        for n in 1...5 {
            let b = NSButton(image: Self.star(false), target: self, action: #selector(tap(_:)))
            b.isBordered = false
            b.tag = n
            b.imageScaling = .scaleProportionallyDown
            b.toolTip = "\(n) (press \(n)); 0 clears"
            b.setAccessibilityLabel("\(n) star\(n == 1 ? "" : "s")")
            b.widthAnchor.constraint(equalToConstant: 20).isActive = true
            b.heightAnchor.constraint(equalToConstant: 20).isActive = true
            buttons.append(b)
            stack.addArrangedSubview(b)
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel("Rating")
    }
    required init?(coder: NSCoder) { nil }

    private static func star(_ filled: Bool) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        return NSImage(systemSymbolName: filled ? "star.fill" : "star", accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    }

    func show(_ value: Int?) {
        rating = value ?? 0
        for b in buttons {
            let on = b.tag <= rating
            b.image = Self.star(on)
            b.contentTintColor = on ? .systemYellow : NSColor(white: 1, alpha: 0.45)
            b.isEnabled = value != nil
        }
        setAccessibilityValue("\(rating)")
    }

    // In the corner the stars carry their own translucent background; inside
    // the info panel they sit on the panel's.
    var chrome = true {
        didSet { layer?.backgroundColor = chrome ? OverlayStyle.background : nil }
    }

    func flash(_ text: String) {
        message.stringValue = text
        message.isHidden = false
        messageTimer?.invalidate()
        messageTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.message.isHidden = true }
        }
    }

    // Clicking the current rating again clears it.
    @objc private func tap(_ sender: NSButton) { onRate?(sender.tag == rating ? 0 : sender.tag) }
}

// MARK: - Content view

@MainActor final class ViewerContentView: NSView {
    weak var controller: ViewerController?
    let imageLayer = CALayer()
    let spinner = NSProgressIndicator()
    let stars = StarRatingView()
    let note = NSTextField(labelWithString: "")
    private let overlay = NSStackView()
    private let panel = NSView()
    private let panelStack = NSStackView()
    private let histogramView = HistogramView()
    private let exposureLabel = OverlayStyle.label(size: 12, color: OverlayStyle.primaryText)
    private let balanceLabel = OverlayStyle.label(size: 11, color: OverlayStyle.secondaryText)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(imageLayer)
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        note.textColor = .secondaryLabelColor
        note.alignment = .center
        note.translatesAutoresizingMaskIntoConstraints = false
        note.isHidden = true
        overlay.orientation = .vertical
        overlay.alignment = .trailing
        overlay.spacing = 6
        overlay.translatesAutoresizingMaskIntoConstraints = false
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 8
        panel.layer?.backgroundColor = OverlayStyle.background
        panelStack.orientation = .vertical
        panelStack.alignment = .leading
        panelStack.spacing = 5
        panelStack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 6, right: 8)
        panelStack.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(panelStack)
        histogramView.translatesAutoresizingMaskIntoConstraints = false
        [histogramView, exposureLabel, balanceLabel].forEach(panelStack.addArrangedSubview)
        NSLayoutConstraint.activate([
            panelStack.leadingAnchor.constraint(equalTo: panel.leadingAnchor), panelStack.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            panelStack.topAnchor.constraint(equalTo: panel.topAnchor), panelStack.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            panel.widthAnchor.constraint(equalToConstant: OverlayStyle.panelWidth),
            histogramView.widthAnchor.constraint(equalToConstant: OverlayStyle.panelWidth - 16),
            histogramView.heightAnchor.constraint(equalToConstant: 40),
        ])
        [spinner, note, overlay].forEach(addSubview)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor), spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            note.centerXAnchor.constraint(equalTo: centerXAnchor), note.centerYAnchor.constraint(equalTo: centerYAnchor),
            overlay.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            overlay.topAnchor.constraint(equalTo: topAnchor, constant: 12),
        ])
        applySettings()
    }

    // With the histogram or the shooting info on, the stars move into that
    // panel (below the data); otherwise they sit alone in the corner.
    func applySettings() {
        let prefs = UserDefaults.standard
        let showHistogram = prefs.bool(forKey: OverlayStyle.histogramKey)
        let showInfo = prefs.bool(forKey: OverlayStyle.infoKey)
        let showRating = prefs.bool(forKey: OverlayStyle.ratingKey)
        let panelOn = showHistogram || showInfo
        histogramView.isHidden = !showHistogram
        exposureLabel.isHidden = !showInfo || exposureLabel.stringValue.isEmpty
        balanceLabel.isHidden = !showInfo || balanceLabel.stringValue.isEmpty
        stars.removeFromSuperview()
        overlay.arrangedSubviews.forEach { overlay.removeArrangedSubview($0); $0.removeFromSuperview() }
        if panelOn {
            overlay.addArrangedSubview(panel)
            if showRating { stars.chrome = false; panelStack.addArrangedSubview(stars) }
        } else if showRating {
            stars.chrome = true
            overlay.addArrangedSubview(stars)
        }
    }

    func showInfo(_ info: ShotInfo?, histogram: Histogram?) {
        histogramView.histogram = histogram
        exposureLabel.stringValue = info?.exposureLine ?? ""
        balanceLabel.stringValue = info?.whiteBalanceLine ?? ""
        let showInfo = UserDefaults.standard.bool(forKey: OverlayStyle.infoKey)
        exposureLabel.isHidden = !showInfo || exposureLabel.stringValue.isEmpty
        balanceLabel.isHidden = !showInfo || balanceLabel.stringValue.isEmpty
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        imageLayer.frame = bounds.insetBy(dx: 0, dy: 0)
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func keyDown(with event: NSEvent) {
        if controller?.handle(event) != true { super.keyDown(with: event) }
    }
}

// MARK: - Overlay style and histogram view

enum OverlayStyle {
    static let histogramKey = "viewerShowHistogram"
    static let infoKey = "viewerShowShootingInfo"
    static let ratingKey = "viewerShowRating"
    static let panelWidth: CGFloat = 168
    // Light, see-through dark wash: readable on bright photos, unobtrusive on dark ones.
    static let background = NSColor(white: 0, alpha: 0.28).cgColor
    static let primaryText = NSColor(white: 1, alpha: 0.92)
    static let secondaryText = NSColor(white: 1, alpha: 0.7)

    @MainActor static func label(size: CGFloat, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.6)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = .zero
        label.shadow = shadow
        return label
    }
}

@MainActor final class HistogramView: NSView {
    var histogram: Histogram? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor(white: 0, alpha: 0.18).cgColor)
        context.fill(bounds)
        guard let h = histogram else { return }
        // Screen blending: overlapping channels turn toward white, as in Lightroom.
        context.setBlendMode(.screen)
        let channels: [([Float], NSColor)] = [(h.red, .systemRed), (h.green, .systemGreen), (h.blue, .systemBlue)]
        for (values, color) in channels where !values.isEmpty {
            let path = CGMutablePath()
            let step = bounds.width / CGFloat(values.count - 1)
            path.move(to: CGPoint(x: 0, y: 0))
            for (i, v) in values.enumerated() {
                path.addLine(to: CGPoint(x: CGFloat(i) * step, y: CGFloat(v) * (bounds.height - 1)))
            }
            path.addLine(to: CGPoint(x: bounds.width, y: 0))
            path.closeSubpath()
            context.addPath(path)
            context.setFillColor(color.withAlphaComponent(0.75).cgColor)
            context.fillPath()
        }
    }
}

// MARK: - Window

// Only a close by the user (keys, close button) brings Finder forward and
// selects the last photo; closing because another app came forward or because
// a new file was opened must not steal focus or undo the new selection.
enum ViewerCloseReason { case user, otherApp, replaced, disabled }

// A key panel that takes the keyboard without activating Quick Loop: since
// macOS 14 an app opened from a background key press may not take focus, and
// Quick Look itself also leaves Finder the active app.
final class ViewerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// A Quick Look-like window for photos: neighbour prefetch for instant
// arrows, wrap-around within the folder, and XMP star ratings (0-5).
@MainActor final class ViewerController: NSObject, NSWindowDelegate, NSToolbarDelegate, NSSharingServicePickerToolbarItemDelegate {
    private let window: ViewerPanel
    private let content = ViewerContentView()
    private let images: ViewerImages
    private let listQueue = DispatchQueue(label: "quickloop.viewer.list", qos: .userInitiated)
    private nonisolated let folder: FolderCache
    private let ratingQueue = DispatchQueue(label: "quickloop.viewer.rating", qos: .userInitiated)
    private(set) var current: URL
    private var neighbours: [String: (prev: URL?, next: URL?)] = [:]
    private var generation = 0
    private var pendingMove = false
    private var deleting = false
    private var lastDirection = 1
    private var refineWork: DispatchWorkItem?
    private var syncWork: DispatchWorkItem?
    private var pendingRatings: [String: UUID] = [:]
    private var ratings: [String: Int] = [:]
    private var kelvins: [String: Int?] = [:]
    private var shownInfo: (url: URL, info: ShotInfo, histogram: Histogram?)?
    private let kelvinWork = LatestWork(label: "quickloop.viewer.kelvin")
    private let sidecarHider = SidecarHider()
    private let onClose: (URL, ViewerCloseReason) -> Void
    private var closeReason = ViewerCloseReason.user
    private let syncFinder: (URL) -> Void
    private let trash: @Sendable (PhotoTrashTarget) throws -> Void
    var displayedURL: URL? { shownInfo?.url }
    var displayedRating: Int { content.stars.rating }
    var hasPendingRating: Bool { !pendingRatings.isEmpty }
    var isDeleting: Bool { deleting }
    private let openWithItem = NSToolbarItem.Identifier("openWith")
    private let shareItem = NSToolbarItem.Identifier("share")
    private var openWithButton: NSButton?
    private(set) var shownAt: [String: Double] = [:] // diagnostics: time to first image

    init?(file: URL, selection: PhotoSelection? = nil, onClose: @escaping (URL, ViewerCloseReason) -> Void, syncFinder: @escaping (URL) -> Void,
         trash: @escaping @Sendable (PhotoTrashTarget) throws -> Void = { try $0.moveToTrash() }) {
        folder = FolderCache(selection: selection)
        self.trash = trash
        current = file
        self.onClose = onClose
        self.syncFinder = syncFinder
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        let scale = screen.backingScaleFactor
        images = ViewerImages(maxPixel: Int(max(screen.frame.width, screen.frame.height) * scale))
        window = ViewerPanel(contentRect: Self.initialFrame(for: file, on: screen),
                             styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.becomesKeyOnlyIfNeeded = false
        window.hidesOnDeactivate = false
        window.isFloatingPanel = false
        window.level = .floating
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.tabbingMode = .disallowed
        window.delegate = self
        window.minSize = NSSize(width: 360, height: 240)
        let background = NSVisualEffectView()
        background.material = .underWindowBackground
        background.blendingMode = .behindWindow
        background.state = .followsWindowActiveState
        window.contentView = background
        content.controller = self
        content.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(content)
        if let guide = window.contentLayoutGuide as? NSLayoutGuide {
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: guide.leadingAnchor), content.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
                content.topAnchor.constraint(equalTo: guide.topAnchor), content.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            ])
        }
        let toolbar = NSToolbar(identifier: "QuickLoopViewer")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        content.stars.onRate = { [weak self] in self?.setRating($0) }
    }

    // Size the window to the photo's aspect ratio, like Quick Look.
    private static func initialFrame(for file: URL, on screen: NSScreen) -> NSRect {
        var aspect: CGFloat = 3.0 / 2.0
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0 {
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            aspect = orientation >= 5 ? h / w : w / h
        }
        let area = screen.visibleFrame.insetBy(dx: screen.visibleFrame.width * 0.1, dy: screen.visibleFrame.height * 0.08)
        var size = NSSize(width: area.width, height: area.width / aspect)
        if size.height > area.height { size = NSSize(width: area.height * aspect, height: area.height) }
        return NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height + 28)
    }

    func present() {
        window.orderFrontRegardless()
        window.makeKey()
        window.makeFirstResponder(content)
        show(current)
    }

    func close(_ reason: ViewerCloseReason = .user) {
        closeReason = reason
        window.performClose(nil)
    }

    var isKey: Bool { window.isKeyWindow }

    // Called when a menu toggle changes while the viewer is open.
    func applyOverlaySettings() { content.applySettings() }

    // MARK: Navigation

    private func show(_ url: URL) {
        generation &+= 1
        let token = generation
        current = url
        window.title = url.lastPathComponent
        window.representedURL = url
        updateOpenWith()
        content.note.isHidden = true
        refineWork?.cancel()
        let started = ProcessInfo.processInfo.systemUptime
        if let box = images.cached(url) {
            display(box, for: url, started: started)
        } else {
            content.imageLayer.contents = nil
            shownInfo = nil
            content.showInfo(nil, histogram: nil)
            content.spinner.startAnimation(nil)
            images.keep(wantedFiles())
            images.load(url) { [weak self] box in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.generation == token else { return }
                        if let box { self.display(box, for: url, started: started) }
                        else { self.content.spinner.stopAnimation(nil); self.content.note.stringValue = "No preview available"; self.content.note.isHidden = false }
                    }
                }
            }
        }
        showRating(for: url)
        prefetch(from: url)
        scheduleFinderSync()
        if UserDefaults.standard.bool(forKey: "hideSidecars") { sidecarHider.hide(in: url.deletingLastPathComponent()) }
    }

    // The kelvin value arrives after the image (it needs the RAW engine), so
    // the white-balance line shows the mode first and the kelvin when ready.
    private func showInfo(_ box: ImageBox, for url: URL) {
        var info = box.info
        if let known = kelvins[url.path] { info.kelvin = known }
        shownInfo = (url, info, box.histogram)
        content.showInfo(info, histogram: box.histogram)
        guard PhotoNavigation.isRAW(url), kelvins[url.path] == nil, UserDefaults.standard.bool(forKey: OverlayStyle.infoKey) else { return }
        kelvinWork.run(key: url.path) { [weak self] in
            let kelvin = ShotInfo.asShotKelvin(url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.kelvins[url.path] = .some(kelvin)
                    if self.kelvins.count > 512 { self.kelvins = [url.path: kelvin] }
                    guard var shown = self.shownInfo, shown.url == url, self.current == url else { return }
                    shown.info.kelvin = kelvin
                    self.shownInfo = shown
                    self.content.showInfo(shown.info, histogram: shown.histogram)
                }
            }
        }
    }

    private func display(_ box: ImageBox, for url: URL, started: Double) {
        content.spinner.stopAnimation(nil)
        content.imageLayer.contents = box.image
        showInfo(box, for: url)
        shownAt[url.lastPathComponent] = (ProcessInfo.processInfo.systemUptime - started) * 1000
        // A small embedded preview (some Sony / Panasonic models) is replaced by a
        // developed screen-size image if the user stays on this photo.
        guard !box.developed, CGFloat(max(box.image.width, box.image.height)) < CGFloat(images.maxPixel) * 0.75 else { return }
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == token else { return }
                self.images.load(url, develop: true) { box in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard self.generation == token, let box else { return }
                            self.content.imageLayer.contents = box.image
                            self.showInfo(box, for: url)
                        }
                    }
                }
            }
        }
        refineWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func wantedFiles() -> [URL] {
        var urls = [current]
        if let n = neighbours[current.path] {
            if let p = n.prev { urls.append(p) }
            if let x = n.next { urls.append(x); if let x2 = neighbours[x.path]?.next { urls.append(x2) } }
        }
        return urls
    }

    // Prefetch the photo after next in the direction of travel, plus one behind.
    private func prefetch(from url: URL, refresh: Bool = false) {
        let direction = lastDirection
        listQueue.async { [weak self, folder] in
            if refresh { folder.clear() }
            let next = try? folder.next(near: url, direction: 1)
            let prev = try? folder.next(near: url, direction: -1)
            let ahead = (direction == 1 ? next : prev).flatMap { try? folder.next(near: $0, direction: direction) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.current == url, !self.deleting else { return }
                    self.neighbours[url.path] = (prev ?? nil, next ?? nil)
                    if let ahead, let step = (direction == 1 ? next : prev) {
                        var entry = self.neighbours[step.path] ?? (nil, nil)
                        if direction == 1 { entry.next = ahead; entry.prev = url } else { entry.prev = ahead; entry.next = url }
                        self.neighbours[step.path] = entry
                    }
                    if self.neighbours.count > 64 { self.neighbours = self.neighbours.filter { $0.key == self.current.path } }
                    let wanted = [url] + [next, prev, ahead].compactMap { $0 ?? nil }
                    self.images.keep(wanted)
                    for file in wanted.dropFirst() { self.images.load(file) { _ in } }
                    if self.pendingMove { self.pendingMove = false; self.move(self.lastDirection, canRefresh: !refresh) }
                }
            }
        }
    }

    private func move(_ direction: Int, canRefresh: Bool = true) {
        lastDirection = direction
        guard let known = neighbours[current.path] else { pendingMove = true; return }
        guard let target = direction == 1 ? known.next : known.prev, target != current else { return }
        // A prefetched neighbour can disappear before the next keystroke.
        // Rebuild once from the current file, keeping the original selection.
        var metadata = stat()
        guard lstat(target.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
            if canRefresh {
                neighbours.removeAll()
                pendingMove = true
                prefetch(from: current, refresh: true)
            }
            return
        }
        show(target)
    }

    private func scheduleFinderSync() {
        syncWork?.cancel()
        let url = current
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.syncFinder(url) } }
        syncWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    // MARK: Ratings

    private func showRating(for url: URL) {
        if let known = ratings[url.path] { content.stars.show(known); return }
        content.stars.show(0)
        ratingQueue.async { [weak self] in
            let value = XMPRating.read(for: url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.ratings[url.path] == nil else { return }
                    self.ratings[url.path] = value
                    if self.current == url { self.content.stars.show(value) }
                }
            }
        }
    }

    private func setRating(_ value: Int) {
        guard !deleting else { return }
        let url = current
        let request = UUID()
        pendingRatings[url.path] = request
        ratings[url.path] = value
        content.stars.show(value)
        ratingQueue.async { [weak self] in
            var failure: String?
            do { try XMPRating.write(value, for: url, hide: UserDefaults.standard.bool(forKey: "hideSidecars")) }
            catch {
                failure = (error as NSError).domain == NSCocoaErrorDomain && [513, 642].contains((error as NSError).code)
                    ? "Read-only — not saved" : "Not saved"
                NSLog("Quick Loop: rating not saved (%@).", String(describing: type(of: error)))
            }
            // Only the last queued edit may change the displayed rating.
            let saved = failure == nil ? value : XMPRating.read(for: url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.pendingRatings[url.path] == request else { return }
                    self.pendingRatings[url.path] = nil
                    guard let failure else { return }
                    self.ratings[url.path] = saved
                    guard self.current == url else { return }
                    self.content.stars.show(saved)
                    self.content.stars.flash(failure)
                }
            }
        }
    }

    // Serialize trash behind pending rating writes and folder scans. Old
    // prefetch callbacks cannot repopulate navigation while deletion is active.
    private func deleteCurrent() {
        guard !deleting, shownInfo?.url == current else { return }
        let target: PhotoTrashTarget
        do { target = try PhotoTrashTarget(current) }
        catch { PhotoDeletion.showError(error, parent: window); return }
        deleting = true
        pendingMove = false
        syncWork?.cancel()
        PhotoDeletion.confirm(target, parent: window) { [weak self] confirmed in
            guard let self else { return }
            guard confirmed else { self.deleting = false; self.scheduleFinderSync(); return }
            self.ratingQueue.async { [weak self] in
                guard let self else { return }
                self.listQueue.async { [weak self, folder = self.folder, trash = self.trash] in
                    var next: URL?
                    var failure: Error?
                    do {
                        folder.clear()
                        next = try folder.next(near: target.url, direction: 1)
                        try trash(target)
                        folder.clear()
                    } catch { failure = error }
                    let result = next
                    let problem = failure
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            self.deleting = false
                            if let problem { PhotoDeletion.showError(problem, parent: self.window); return }
                            guard self.current == target.url, self.window.isVisible else { return }
                            self.neighbours.removeAll()
                            self.images.clear()
                            if let result, result != target.url {
                                self.show(result)
                                self.syncFinder(result)
                            } else {
                                // There is no surviving image to reveal in Finder.
                                self.close(.replaced)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Keys

    func handle(_ event: NSEvent) -> Bool {
        if deleting { return true }
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods == .command, event.charactersIgnoringModifiers == "w" { close(); return true }
        if mods == .option, event.keyCode == 49 { toggleFill(); return true }
        // Digits need Shift on some layouts (French AZERTY), so Shift is allowed
        // for the rating keys only; the typed character decides.
        if mods.isSubset(of: .shift), let ch = event.characters, ch.count == 1, let n = Int(ch), XMPRating.range.contains(n) {
            setRating(n); return true
        }
        guard mods.isEmpty else { return false }
        switch event.keyCode {
        case 51, 117:
            if !event.isARepeat { deleteCurrent() }
            return true
        case 123, 126: move(-1); return true
        case 124, 125: move(1); return true
        case 49, 53:
            if event.keyCode == 53, filledFrom != nil { toggleFill(); return true }
            close(); return true
        default: break
        }
        return false
    }

    // Option-Space: fill the screen (and back), like Quick Look's full screen.
    private var filledFrom: NSRect?
    private func toggleFill() {
        if let previous = filledFrom {
            filledFrom = nil
            window.setFrame(previous, display: true, animate: true)
        } else if let screen = window.screen ?? NSScreen.main {
            filledFrom = window.frame
            window.setFrame(screen.frame, display: true, animate: true)
        }
    }

    // MARK: Toolbar (Open with…, Share), like Quick Look

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, openWithItem, shareItem] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, openWithItem, shareItem] }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == shareItem {
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            item.delegate = self
            return item
        }
        guard id == openWithItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        let button = NSButton(title: "Open", target: self, action: #selector(openWithDefault))
        button.bezelStyle = .texturedRounded
        openWithButton = button
        item.view = button
        updateOpenWith()
        return item
    }
    nonisolated func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        let path = MainActor.assumeIsolated { current.path }
        return [URL(fileURLWithPath: path)]
    }
    private func updateOpenWith() {
        guard let button = openWithButton else { return }
        if let app = NSWorkspace.shared.urlForApplication(toOpen: current) {
            button.title = "Open with " + FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        } else { button.title = "Open" }
    }
    // The opened app comes forward; closing must not pull Finder over it.
    @objc private func openWithDefault() { NSWorkspace.shared.open(current); close(.otherApp) }

    // MARK: Lifecycle

    func windowWillClose(_ notification: Notification) {
        refineWork?.cancel(); syncWork?.cancel()
        images.clear()
        content.imageLayer.contents = nil
        onClose(current, closeReason)
    }
}
