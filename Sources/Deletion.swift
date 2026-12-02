import AppKit
import Darwin

// The identity captured before confirmation must still name the same regular
// image afterwards. Never follow a symlink or fall back to permanent deletion.
struct PhotoTrashTarget: Sendable {
    let url: URL
    private let device: Int32
    private let inode: UInt64

    init(_ url: URL) throws {
        guard url.isFileURL, PhotoNavigation.isPhoto(url) else { throw CocoaError(.fileReadUnsupportedScheme) }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw POSIXError(.ENOENT) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadNoPermission) }
        self.url = url
        device = info.st_dev
        inode = info.st_ino
    }

    func validate() throws {
        let latest = try Self(url)
        guard latest.device == device, latest.inode == inode else { throw CocoaError(.fileReadUnknown) }
    }

    func moveToTrash() throws {
        try validate()
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}

@MainActor enum PhotoDeletion {
    static let skipConfirmationKey = "skipDeletionConfirmation"

    static func confirm(_ target: PhotoTrashTarget, parent: NSWindow?, completion: @escaping @MainActor (Bool) -> Void) {
        guard !UserDefaults.standard.bool(forKey: skipConfirmationKey) else { completion(true); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move “\(target.url.lastPathComponent)” to Trash?"
        alert.informativeText = "Only this image will be moved. You can restore it from Trash. XMP sidecars and other files will be kept."
        alert.addButton(withTitle: "Move to Trash").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        let finish: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            let confirmed = response == .alertFirstButtonReturn
            if confirmed, alert.suppressionButton?.state == .on {
                UserDefaults.standard.set(true, forKey: skipConfirmationKey)
            }
            completion(confirmed)
        }
        if let parent { alert.beginSheetModal(for: parent, completionHandler: finish) }
        else {
            alert.window.level = .floating
            alert.window.orderFrontRegardless()
            finish(alert.runModal())
        }
    }

    static func showError(_ error: Error, parent: NSWindow? = nil) {
        let alert = NSAlert()
        alert.messageText = "Could not move image to Trash"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        if let parent { alert.beginSheetModal(for: parent) }
        else { alert.window.level = .floating; alert.window.orderFrontRegardless(); alert.runModal() }
    }
}
