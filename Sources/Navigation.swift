import Foundation
import CoreGraphics

enum KeyboardRegistration {
    static let mask = CGEventMask(1) << CGEventType.keyDown.rawValue

    static func accepts(_ registered: CGEventMask, enabled: Bool) -> Bool {
        enabled && registered & mask != 0
    }

    // A live Mach port alone does not guarantee delivery of keyboard events.
    static func currentProcessHasKeys() -> Bool? {
        var entries = [CGEventTapInformation](repeating: .init(), count: 256)
        var count: UInt32 = 0
        guard CGGetEventTapList(UInt32(entries.count), &entries, &count) == .success,
              count > 0, count < entries.count else { return nil }
        let pid = ProcessInfo.processInfo.processIdentifier
        return entries.prefix(Int(count)).contains {
            $0.tappingProcess == pid && $0.options == .defaultTap &&
            accepts($0.eventsOfInterest, enabled: $0.enabled)
        }
    }
}

enum PhotoNavigation {
    // A failed Finder request temporarily backs off, but never permanently
    // disables navigation merely because the UI permission check failed.
    static func canAttemptFinder(now: TimeInterval, retryAfter: TimeInterval) -> Bool {
        now >= retryAfter
    }
    static let cameraRAW: Set<String> = [
        "arw", "srf", "sr2", "crw", "cr2", "cr3", "nef", "nrw", "raf", "rw2", "raw", "rwl", "orf", "ori",
        "pef", "ptx", "srw", "3fr", "fff", "iiq", "mos", "mrw", "x3f", "erf", "kdc", "dcr", "mef"
    ]
    static let extensions = cameraRAW.union([
        "jpg", "jpeg", "jpe", "jfif", "jp2", "jxl", "png", "heic", "heif", "tif", "tiff",
        "gif", "bmp", "webp", "avif", "psd", "dng"
    ])
    static func isRAW(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "dng" || cameraRAW.contains(ext)
    }
    static func isPhoto(_ url: URL) -> Bool { isPhotoName(url.lastPathComponent) }
    static func isPhotoName(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ext = name[name.index(after: dot)...]
        return !ext.isEmpty && ext.count <= 4 && extensions.contains(ext.lowercased())
    }
    // Finder-like natural order (IMG_2 before IMG_10), with a deterministic tie-break.
    static func precedes(_ a: String, _ b: String) -> Bool {
        let order = a.localizedStandardCompare(b)
        return order == .orderedSame ? a < b : order == .orderedAscending
    }
    static func sorted(_ urls: [URL]) -> [URL] {
        urls.sorted {
            let order = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }
    // Navigation always wraps; one eligible photo loops to itself.
    static func next(in urls: [URL], current: URL, direction: Int) -> URL? {
        guard direction == 1 || direction == -1, !urls.isEmpty,
              let index = urls.firstIndex(where: { $0.standardizedFileURL.path == current.standardizedFileURL.path }) else { return nil }
        return urls[(index + direction + urls.count) % urls.count]
    }

    // Tap health decides whether the slow recovery timer is needed at all.
    // A healthy tap needs no idle timer; a missing tap (for example Accessibility
    // granted late after a login launch) is retried until it can be installed.
    static func needsRecoveryTimer(enabled: Bool, tapHealthy: Bool) -> Bool { enabled && !tapHealthy }

    // A stuck request must never keep swallowing arrows (fail open).
    static let busyTimeout: TimeInterval = 6
    static func shouldSwallowWhileBusy(busySince: TimeInterval, now: TimeInterval) -> Bool {
        now - busySince < busyTimeout
    }
}

// A selection is a fixed list, even when filtering leaves only one image.
// Store paths rather than URL resource caches and never enumerate subfolders.
struct PhotoSelection: Sendable {
    private let paths: [String]
    private let indices: [String: Int]
    var first: URL { URL(fileURLWithPath: paths[0], isDirectory: false) }
    var count: Int { paths.count }

    private static func regular(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    init?(finderOutput: String) {
        let entries = finderOutput.split(separator: "\0", omittingEmptySubsequences: false)

        var seen = Set<String>()
        var files: [URL] = []
        for entry in entries {
            guard entry.first == "/" else { continue }
            let path = String(entry)
            let url = URL(fileURLWithPath: path, isDirectory: false)
            guard PhotoNavigation.isPhoto(url), seen.insert(path).inserted,
                  Self.regular(path) else { continue }
            files.append(url)
        }
        guard !files.isEmpty else { return nil }
        paths = PhotoNavigation.sorted(files).map(\.path)
        indices = Dictionary(paths.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
    }

    func next(near current: URL, direction: Int) -> URL? {
        guard direction == 1 || direction == -1, var i = indices[current.path] else { return nil }
        for _ in paths.indices {
            i = (i + direction + paths.count) % paths.count
            if Self.regular(paths[i]) { return URL(fileURLWithPath: paths[i], isDirectory: false) }
        }
        return nil
    }
}

// Streaming nearest-neighbour search in natural order with wrap-around.
// At most three comparisons per name, no sorting and no retained array.
struct NeighbourScan {
    let selected: String
    private(set) var found = false
    private var firstBefore: String?, previous: String?, following: String?, lastAfter: String?

    init(selected: String) { self.selected = selected }

    mutating func add(_ name: String) {
        if name == selected { found = true; return }
        if PhotoNavigation.precedes(name, selected) {
            if previous.map({ PhotoNavigation.precedes($0, name) }) ?? true { previous = name }
            if firstBefore.map({ PhotoNavigation.precedes(name, $0) }) ?? true { firstBefore = name }
        } else {
            if following.map({ PhotoNavigation.precedes(name, $0) }) ?? true { following = name }
            if lastAfter.map({ PhotoNavigation.precedes($0, name) }) ?? true { lastAfter = name }
        }
    }

    func target(direction: Int) -> String? {
        guard found else { return nil }
        return direction == 1 ? (following ?? firstBefore ?? selected) : (previous ?? lastAfter ?? selected)
    }
}

// Keeps only short-lived photo names of one folder, never URL resource metadata
// or decoded photos. Validity is tied to the folder's inode and modification
// time, so additions, deletions and renames are seen on the next arrow.
// Confined to one serial queue by its owner.
final class FolderCache: @unchecked Sendable {
    static let maxNames = 65_536
    // Estimated retained cost: array slot plus out-of-line string storage.
    static let maxCost = 2 * 1024 * 1024
    static let maxAge: TimeInterval = 10

    private struct Stamp: Equatable { let dev: Int32; let ino: UInt64; let sec: Int; let nsec: Int }
    private var folder: String?
    private var stamp: Stamp?
    private var names: [String] = []
    private var overflow = false
    private var updated: TimeInterval = -.infinity
    private(set) var scans = 0
    var cachedCount: Int { names.count }
    var isStreaming: Bool { overflow }
    private let selection: PhotoSelection?
    private let nameLimit: Int
    private let costLimit: Int
    private let accept: @Sendable (String) -> Bool

    init(selection: PhotoSelection? = nil, maxNames: Int = FolderCache.maxNames, maxCost: Int = FolderCache.maxCost,
         accept: @escaping @Sendable (String) -> Bool = { PhotoNavigation.isPhotoName($0) }) {
        self.selection = selection
        nameLimit = maxNames
        costLimit = maxCost
        self.accept = accept
    }

    func clear() {
        folder = nil
        stamp = nil
        names = []
        overflow = false
        updated = -.infinity
    }

    static func cost(of name: String) -> Int {
        let bytes = name.utf8.count
        return MemoryLayout<String>.stride + (bytes > 15 ? bytes + 32 : 0)
    }

    private static func stamp(of path: String) throws -> Stamp {
        var st = stat()
        guard stat(path, &st) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { throw POSIXError(.ENOTDIR) }
        return Stamp(dev: st.st_dev, ino: st.st_ino, sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec)
    }

    // Regular, visible photo files of the immediate folder: skips dot files,
    // UF_HIDDEN files, directories, packages, symlinks and sidecars such as XMP.
    static func forEachPhoto(in path: String, accept: (String) -> Bool = PhotoNavigation.isPhotoName, _ body: (String) -> Void) throws {
        guard let dir = opendir(path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { closedir(dir) }
        let fd = dirfd(dir)
        var st = stat()
        while let entry = readdir(dir) {
            let type = entry.pointee.d_type
            guard type == DT_REG || type == DT_UNKNOWN else { continue }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            guard !name.hasPrefix("."), accept(name),
                  fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
                  (st.st_mode & S_IFMT) == S_IFREG,
                  st.st_flags & UInt32(UF_HIDDEN) == 0 else { continue }
            body(name)
        }
    }

    func next(near current: URL, direction: Int) throws -> URL? {
        guard direction == 1 || direction == -1 else { return nil }
        if let selection { return selection.next(near: current, direction: direction) }
        let parentURL = current.deletingLastPathComponent().standardizedFileURL
        let parent = parentURL.path
        let selected = current.lastPathComponent
        let now = ProcessInfo.processInfo.systemUptime
        let stamp = try Self.stamp(of: parent)
        if folder != parent || self.stamp != stamp || now - updated >= Self.maxAge {
            clear()
            var collected: [String] = []
            var cost = 0
            var canCache = true
            var scan = NeighbourScan(selected: selected)
            try Self.forEachPhoto(in: parent, accept: accept) { name in
                scan.add(name)
                guard canCache else { return }
                cost += Self.cost(of: name)
                if collected.count < nameLimit && cost <= costLimit { collected.append(name) }
                else { canCache = false; collected = [] }
            }
            scans += 1
            folder = parent
            self.stamp = stamp
            updated = now
            if canCache { names = collected } else { overflow = true }
            return scan.target(direction: direction).map { parentURL.appendingPathComponent($0) }
        }
        var scan = NeighbourScan(selected: selected)
        if overflow {
            try Self.forEachPhoto(in: parent, accept: accept) { scan.add($0) }
            scans += 1
        } else {
            for name in names { scan.add(name) }
        }
        return scan.target(direction: direction).map { parentURL.appendingPathComponent($0) }
    }
}
