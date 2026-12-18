import AppKit
import ApplicationServices
import CoreGraphics
import CoreServices
import Darwin
import Foundation
import ServiceManagement

private let replayTag: Int64 = 0x514C484C
private let finderID = "com.apple.finder"
private let leftArrow: Int64 = 123
private let rightArrow: Int64 = 124
private let spaceKey: Int64 = 49

private func axValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
}

private func axFileURL(_ element: AXUIElement, depth: Int, deadline: TimeInterval) -> URL? {
    AXUIElementSetMessagingTimeout(element, 0.04)
    if let value = axValue(element, "AXURL"), CFGetTypeID(value) == CFURLGetTypeID() {
        let url = value as! URL
        return (url as NSURL).filePathURL ?? (url.isFileURL ? url : nil)
    }
    guard depth > 0, ProcessInfo.processInfo.systemUptime < deadline,
          let children = axValue(element, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
    for child in children {
        if let url = axFileURL(child, depth: depth - 1, deadline: deadline) { return url }
    }
    return nil
}

// Run on the serial worker, never inside the keyboard tap. Finder's icon
// view may expose only visible children, so query the selected array itself.
private func selectedPaths(pid: pid_t) -> String? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    guard let focus = axValue(app, kAXFocusedUIElementAttribute),
          CFGetTypeID(focus) == AXUIElementGetTypeID() else { return nil }
    let view = focus as! AXUIElement
    AXUIElementSetMessagingTimeout(view, 0.8)
    let deadline = ProcessInfo.processInfo.systemUptime + 4
    for key in ["AXSelectedChildren", kAXSelectedRowsAttribute] {
        guard let items = axValue(view, key) as? [AXUIElement], items.count > 1 else { continue }
        var paths = [String]()
        paths.reserveCapacity(items.count)
        for item in items {
            guard ProcessInfo.processInfo.systemUptime < deadline,
                  let url = axFileURL(item, depth: 3, deadline: deadline), url.isFileURL else { return nil }
            paths.append(url.path)
        }
        return paths.joined(separator: "\0")
    }
    return nil
}

private enum FinderPick {
    case single(URL)
    case multiple
}

@MainActor private func finderSelectedViewerFile() -> URL? {
    guard case .single(let url) = finderPick() else { return nil }
    return url
}

// Focus checks are independent of AX's selection count. Finder can expose
// only visible rows or no selected children at all while selecting a folder.
@MainActor private func finderCanPreview() -> Bool {
    guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == finderID else { return false }
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(ax, 0.08)
    guard let value = axValue(ax, kAXFocusedUIElementAttribute),
          CFGetTypeID(value) == AXUIElementGetTypeID() else { return true }
    let focused = value as! AXUIElement
    AXUIElementSetMessagingTimeout(focused, 0.05)
    let role = axString(focused, kAXRoleAttribute)
    return role != kAXTextFieldRole && role != kAXTextAreaRole && role != kAXComboBoxRole
}

// Only query the count on the event tap for large selections.
@MainActor private func finderPick() -> FinderPick? {
    guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == finderID else { return nil }
    let deadline = ProcessInfo.processInfo.systemUptime + 0.15
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(ax, 0.08)
    guard let value = axValue(ax, kAXFocusedUIElementAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    let focused = value as! AXUIElement
    AXUIElementSetMessagingTimeout(focused, 0.05)
    let role = axString(focused, kAXRoleAttribute)
    if role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole { return nil }
    var selected: [AXUIElement] = []
    for key in ["AXSelectedChildren", kAXSelectedRowsAttribute] {
        guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        var count: CFIndex = 0
        if AXUIElementGetAttributeValueCount(focused, key as CFString, &count) == .success {
            if count > 1 { return .multiple }
            if count == 0 { continue }
        }
        if let items = axValue(focused, key) as? [AXUIElement], !items.isEmpty {
            if items.count > 1 { return .multiple }
            selected = items
            break
        }
    }
    guard selected.count == 1, ProcessInfo.processInfo.systemUptime < deadline,
          let url = axFileURL(selected[0], depth: 3, deadline: deadline),
          PhotoNavigation.isPhoto(url) else { return nil }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
    return .single(url)
}

private func axString(_ element: AXUIElement, _ attribute: String) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
    return value as? String
}

// The Finder Quick Look panel is currently exposed as an AX window with
// subrole "Quick Look". The subrole value is not a documented compatibility contract.
// Unknown windows always fail open; no title or screen-coordinate heuristics.
// The whole check has a small time budget because it runs on the event-tap path.
@MainActor private func quickLookIsOpen() -> Bool {
    guard let app = NSWorkspace.shared.frontmostApplication,
          app.bundleIdentifier == finderID else { return false }
    let deadline = ProcessInfo.processInfo.systemUptime + 0.15
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(ax, 0.08)
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &result) == .success,
          let windows = result as? [AXUIElement] else { return false }
    // Finder may keep focus on its underlying window; look for the preview
    // among its accessibility windows.
    var found = false
    for window in windows {
        guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
        AXUIElementSetMessagingTimeout(window, 0.04)
        if axString(window, kAXSubroleAttribute) == "Quick Look" { found = true; break }
    }
    guard found, ProcessInfo.processInfo.systemUptime < deadline else { return false }
    // Never take arrows from a Finder text field (rename, search, Go to Folder).
    var focused: CFTypeRef?
    if AXUIElementCopyAttributeValue(ax, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
       let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.04)
        let role = axString(element, kAXRoleAttribute)
        if role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole { return false }
    }
    return true
}

private struct ScriptResult { let ok: Bool; let output: String }
private func script(_ source: String, args: [String] = [], timeout: TimeInterval = 4) -> ScriptResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", source] + args
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return ScriptResult(ok: false, output: "") }
    // Weak: a cancelled timeout must not keep the finished Process alive.
    let killer = DispatchWorkItem { [weak process] in if let process, process.isRunning { process.terminate() } }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    killer.cancel()
    try? out.fileHandleForReading.close()
    // osascript appends a newline; remove just that, not whitespace in file names.
    var output = String(data: data, encoding: .utf8) ?? ""
    if output.hasSuffix("\n") { output.removeLast() }
    return ScriptResult(ok: process.terminationStatus == 0, output: output)
}

// Finder's selection (sele) as alias list (alst), in one Apple event.
// NUL separates even paths containing line breaks.
private let multiSelectionScript = """
with timeout of 5 seconds
    tell application "Finder"
        try
            set picked to selection as «class alst»
        on error
            set picked to get selection
        end try
    end tell
end timeout
set paths to {}
repeat with entry in picked
    try
        set filePath to POSIX path of ((contents of entry) as alias)
        set end of paths to filePath
    end try
end repeat
set AppleScript's text item delimiters to character id 0
return paths as text
"""

private let selectionScript = """
with timeout of 2 seconds
    tell application "Finder"
        set picked to selection
        if (count of picked) is not 1 then return ""
        return POSIX path of ((item 1 of picked) as alias)
    end tell
end timeout
"""
// "missing" means a file vanished or was renamed; it is not a Finder failure.
private let selectScript = """
on run argv
    with timeout of 2 seconds
        try
            set expectedItem to (POSIX file (item 1 of argv)) as alias
            set nextItem to (POSIX file (item 2 of argv)) as alias
        on error
            return "missing"
        end try
        tell application "Finder"
            set picked to selection
            if (count of picked) is not 1 then return "changed"
            if ((item 1 of picked) as alias) is not equal to expectedItem then return "changed"
            select nextItem
            return "ok"
        end tell
    end timeout
end run
"""

// Selects a file in Finder (and optionally brings Finder forward) so the Finder
// selection follows the viewer, like it does with Quick Look.
private let revealScript = """
on run argv
    with timeout of 2 seconds
        try
            set target to (POSIX file (item 1 of argv)) as alias
        on error
            return "missing"
        end try
        tell application "Finder"
            select target
            if (item 2 of argv) is "1" then activate
        end tell
        return "ok"
    end timeout
end run
"""

private enum FinderAccess { case granted, denied, notDetermined, unknown }

// Non-prompting (ask: false) or prompting Automation check for Finder.
// It does not send an Apple event to Finder and never touches the TCC database.
private func finderAccess(ask: Bool) -> FinderAccess {
    let target = NSAppleEventDescriptor(bundleIdentifier: finderID)
    guard let desc = target.aeDesc else { return .unknown }
    let status = AEDeterminePermissionToAutomateTarget(desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
    switch status {
    case noErr: return .granted
    case OSStatus(errAEEventNotPermitted): return .denied
    case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
    default: return .unknown // for example procNotFound while Finder relaunches
    }
}

private enum FinderStep { case none, reached, failed }
private struct NavigationOutcome: Sendable {
    let replay: Bool
    let finder: FinderStep
    static let passThrough = NavigationOutcome(replay: true, finder: .reached)
}
extension FinderStep: Sendable {}

// Runs on the serial worker queue. `stillCurrent` re-checks the Quick Look
// context on the main thread immediately before the selection is changed.
private func performNavigation(cache: FolderCache, direction: Int, stillCurrent: () -> Bool) -> NavigationOutcome {
    let selection = script(selectionScript)
    guard selection.ok else { return NavigationOutcome(replay: true, finder: .failed) }
    guard !selection.output.isEmpty else { return .passThrough }
    let current = URL(fileURLWithPath: selection.output)
    guard PhotoNavigation.isPhoto(current) else { return .passThrough }
    for _ in 0..<2 {
        let next: URL?
        do { next = try cache.next(near: current, direction: direction) }
        catch {
            NSLog("Quick Loop: folder enumeration failed (code %ld). Check Files and Folders permissions.", (error as NSError).code)
            return .passThrough
        }
        guard let next else { return .passThrough }
        if current.standardizedFileURL.path == next.standardizedFileURL.path {
            return NavigationOutcome(replay: false, finder: .reached)
        }
        guard stillCurrent() else { return NavigationOutcome(replay: false, finder: .reached) }
        let result = script(selectScript, args: [current.path, next.path])
        guard result.ok else { return NavigationOutcome(replay: true, finder: .failed) }
        switch result.output {
        case "ok", "changed": return NavigationOutcome(replay: false, finder: .reached)
        case "missing": cache.clear() // rescan once; the folder changed under us
        default: return NavigationOutcome(replay: true, finder: .failed)
        }
    }
    return .passThrough
}

@MainActor private final class Helper: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let prefs = UserDefaults.standard
    private nonisolated let worker = DispatchQueue(label: "quicklook.helper.navigation", qos: .userInitiated)
    // Permission requests may wait for the user; they never block navigation.
    private nonisolated let authQueue = DispatchQueue(label: "quicklook.helper.permissions", qos: .utility)
    private nonisolated let cache = FolderCache() // accessed only on worker
    private var cacheExpiry: DispatchWorkItem?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var status: NSStatusItem!
    private var enabledItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var revealRequested = false
    private var accessibilityItem: NSMenuItem!
    private var inputItem: NSMenuItem!
    private var finderItem: NSMenuItem!
    private var permissionsItem: NSMenuItem!
    private var finderState: FinderAccess = .unknown
    private var lastFinderEventOK = false
    private var finderCheckPending = false
    private var authorizing = false
    private var busy = false
    private var busySince: TimeInterval = 0
    private var requestID: UInt64 = 0
    private var generation: UInt64 = 0
    private var selectAllGeneration: UInt64?
    private var selectAllTime: TimeInterval = 0
    private var keyboardStatus: NSMenuItem!

    // Observe elapsed time only. Mouse taps must never mask a failed key tap.
    private func clicked(since start: TimeInterval) -> Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) < elapsed ||
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .rightMouseDown) < elapsed
    }
    private var enabled = true
    private var permissionTimer: Timer?
    private var permissionDeadline = Date.distantPast
    private var observers: [NSObjectProtocol] = []
    // The last Finder failure is a short backoff, not a permanent navigation gate.
    private var finderRetryAfter: TimeInterval = 0
    private var tapRecoveryTimer: Timer?
    private var viewerEnabled = true
    private var viewerItem: NSMenuItem!
    private var hideSidecarsItem: NSMenuItem!
    private var confirmDeletionItem: NSMenuItem!
    private var deletingPhoto = false
    private var overlayItems: [(NSMenuItem, String)] = []
    private var viewer: ViewerController?
    private var viewerClosedAt: TimeInterval = 0
    private nonisolated let revealQueue = DispatchQueue(label: "quicklook.helper.reveal", qos: .userInitiated)
    private nonisolated let revealLock = NSLock()
    private nonisolated(unsafe) var pendingReveal: (path: String, activate: Bool)?

    // Regular, explicitly colored images (not state images or template symbols).
    private lazy var greenCheck = makeIndicator(checked: true)
    private lazy var grayCircle = makeIndicator(checked: false)
    private func makeIndicator(checked: Bool) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size, flipped: false) { _ in
            if checked {
                NSColor(srgbRed: 52.0 / 255, green: 199.0 / 255, blue: 89.0 / 255, alpha: 1).setStroke()
                let path = NSBezierPath()
                path.lineWidth = 2.1
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.move(to: NSPoint(x: 3.5, y: 8))
                path.line(to: NSPoint(x: 6.7, y: 4.8))
                path.line(to: NSPoint(x: 12.8, y: 11.4))
                path.stroke()
            } else {
                NSColor(srgbRed: 0.56, green: 0.56, blue: 0.58, alpha: 1).setStroke()
                let path = NSBezierPath(ovalIn: NSRect(x: 3.4, y: 3.4, width: 9.2, height: 9.2))
                path.lineWidth = 1.5
                path.stroke()
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = checked ? "Confirmed" : "Not confirmed"
        return image
    }
    private func setIndicator(_ item: NSMenuItem, checked: Bool) {
        // Avoid the native state column, which may recolor even non-template images.
        item.state = .off
        item.image = checked ? greenCheck : grayCircle
        // SDK 27 introduces explicit visibility controls for native menu images.
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
        #endif
    }

    private var iconItems: [(NSMenuItem, MenuBarIcon)] = []

    @objc private func chooseIcon(_ sender: NSMenuItem) {
        guard let style = iconItems.first(where: { $0.0 === sender })?.1 else { return }
        style.select(in: prefs)
        status.button?.image = style.image()
        refreshIconSelection()
    }

    private func refreshIconSelection() {
        let selected = MenuBarIcon.selected(in: prefs)
        for (item, style) in iconItems { item.state = style == selected ? .on : .off }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        resolveDuplicateInstances()
        prefs.register(defaults: ["enabled": true, "menuBarHidden": false, "viewerEnabled": true, "hideSidecars": true,
                                   OverlayStyle.histogramKey: true, OverlayStyle.infoKey: true, OverlayStyle.ratingKey: true])
        prefs.removeObject(forKey: "wrap")
        prefs.removeObject(forKey: "finderConnected") // replaced by a live, non-prompting check
        enabled = prefs.bool(forKey: "enabled")
        viewerEnabled = prefs.bool(forKey: "viewerEnabled")
        // Variable length: the handwritten word is wider than a square item,
        // which would clip the entry stroke of the "l" and the tail of the "p".
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = MenuBarIcon.selected(in: prefs).image()
        status.button?.imagePosition = .imageOnly
        status.button?.toolTip = "Quick Loop"
        let menu = NSMenu(); menu.delegate = self
        let permissions = NSMenu(title: "Permissions")
        permissions.delegate = self
        func item(_ title: String, _ action: Selector?, in targetMenu: NSMenu) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self; targetMenu.addItem(i); return i
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let title = MenuHeader.title(version: version)
        let header = item(title, nil, in: menu)
        header.isEnabled = false
        let label = NSMutableAttributedString(string: title)
        label.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize),
                           range: (title as NSString).range(of: "Quick Loop"))
        header.attributedTitle = label
        menu.addItem(.separator())
        enabledItem = item("Enabled", #selector(toggleEnabled), in: menu)
        viewerItem = item("Quick Loop Photo Viewer", #selector(toggleViewer), in: menu)
        viewerItem.toolTip = "Space opens supported images in the Quick Loop viewer with star ratings. Turn off to use the standard Quick Look."
        for (title, key) in [("Show Histogram", OverlayStyle.histogramKey), ("Show Shooting Info", OverlayStyle.infoKey),
                             ("Show Rating", OverlayStyle.ratingKey)] {
            let overlayItem = item(title, #selector(toggleOverlay(_:)), in: menu)
            overlayItem.representedObject = key
            overlayItem.indentationLevel = 1
            overlayItems.append((overlayItem, key))
        }
        hideSidecarsItem = item("Hide XMP Files in Finder", #selector(toggleHideSidecars), in: menu)
        hideSidecarsItem.toolTip = "Hide rating files in Finder without moving them. ⌘⇧. in Finder shows them."
        hideSidecarsItem.indentationLevel = 1
        confirmDeletionItem = item("Confirm Before Deleting", #selector(toggleDeletionConfirmation), in: menu)
        loginItem = item("Launch at Login", #selector(toggleLogin), in: menu)
        permissionsItem = item("Permissions", nil, in: menu)
        permissionsItem.submenu = permissions
        keyboardStatus = item("Keyboard", #selector(reconnectKeyboard), in: permissions)
        keyboardStatus.toolTip = "Click to reconnect the keyboard after changing permissions."
        accessibilityItem = item("Accessibility", #selector(grantAccessibility), in: permissions)
        inputItem = item("Input Monitoring", #selector(grantInputMonitoring), in: permissions)
        finderItem = item("Finder", #selector(connectFinder), in: permissions)
        menu.addItem(.separator())
        let icons = NSMenu(title: "Menu Bar Icon")
        item(icons.title, nil, in: menu).submenu = icons
        for style in MenuBarIcon.allCases {
            let choice = item(style.title, #selector(chooseIcon(_:)), in: icons)
            choice.image = style.image()
            iconItems.append((choice, style))
        }
        refreshIconSelection()
        _ = item("Hide Menu Bar Icon", #selector(hideMenuBarIcon), in: menu)
        let quitItem = item("Quit", #selector(quit), in: menu)
        quitItem.keyEquivalent = "q"
        status.menu = menu
        status.isVisible = revealRequested || !prefs.bool(forKey: "menuBarHidden")
        if revealRequested { prefs.set(false, forKey: "menuBarHidden") }
        observeSystem()
        installTap()
        refreshMenu()
        refreshFinderAccess()
    }

    private func observeSystem() {
        let center = NSWorkspace.shared.notificationCenter
        // Invalidate queued operations if the user leaves Finder, even if they
        // return before the worker finishes its AppleScript request.
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            let isFinder = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == finderID
            MainActor.assumeIsolated {
                guard let self else { return }
                if isFinder {
                    self.installTap()
                    self.finderRetryAfter = 0
                } else {
                    self.generation &+= 1
                    self.releaseFolderCache()
                    // The viewer floats; like Quick Look it must not stay over other apps.
                    self.viewer?.close(.otherApp)
                }
            }
        })
        // Sleep/wake, screen lock and fast user switching can disable the tap or
        // leave stale state; recover on the corresponding events instead of polling.
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.generation &+= 1
                    self.finderRetryAfter = 0
                    self.releaseFolderCache()
                    self.installTap()
                }
            })
        }
    }

    // Two copies would show two icons and install two keyboard taps.
    private func resolveDuplicateInstances() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }
        guard !others.isEmpty else { return }
        activateForAlert()
        let alert = NSAlert()
        alert.messageText = "Another copy of Quick Loop is running"
        alert.informativeText = "Only one copy should run at a time. Quit the other copy and continue with this one?"
        alert.addButton(withTitle: "Quit Other Copy")
        alert.addButton(withTitle: "Quit This Copy")
        guard alert.runModal() == .alertFirstButtonReturn else { exit(0) }
        for other in others { _ = other.terminate() }
        let deadline = Date().addingTimeInterval(3)
        while others.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        for other in others where !other.isTerminated { _ = other.forceTerminate() }
    }

    private func activateForAlert() {
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }

    func menuWillOpen(_ menu: NSMenu) {
        installTap(); refreshMenu()
        if menu === status.menu { refreshFinderAccess() }
    }
    func menuDidClose(_ menu: NSMenu) {
        guard menu === status.menu else { return }
        // Return pages freed by menu drawing to the system.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { malloc_zone_pressure_relief(nil, 0) }
    }

    private var tapHealthy: Bool {
        guard let tap else { return false }
        return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap) && KeyboardRegistration.currentProcessHasKeys() != false
    }
    private var finderGranted: Bool {
        finderState == .granted || (finderState == .unknown && lastFinderEventOK)
    }

    private func refreshKeyboardStatus() {
        let live = tapHealthy
        keyboardStatus.title = !enabled ? "Keyboard (disabled)" : live ? "Keyboard connected" : "Keyboard disconnected — Retry"
        setIndicator(keyboardStatus, checked: live)
        permissionsItem.title = enabled && !live ? "Permissions — Keyboard disconnected" : "Permissions"
    }

    private func refreshMenu() {
        refreshLoginItem()
        enabledItem.title = enabled ? "Enabled" : "Disabled"
        setIndicator(enabledItem, checked: enabled)
        setIndicator(viewerItem, checked: viewerEnabled)
        viewerItem.isEnabled = enabled
        setIndicator(hideSidecarsItem, checked: prefs.bool(forKey: "hideSidecars"))
        setIndicator(confirmDeletionItem, checked: !prefs.bool(forKey: PhotoDeletion.skipConfirmationKey))
        for (overlayItem, key) in overlayItems { setIndicator(overlayItem, checked: prefs.bool(forKey: key)) }
        let accessibilityGranted = AXIsProcessTrusted()
        let inputGranted = CGPreflightListenEventAccess()
        // An active keyboard tap is authorized by Accessibility; Input Monitoring is
        // only required when the tap cannot be created without it.
        let inputOptional = !inputGranted && accessibilityGranted && tapHealthy
        setIndicator(accessibilityItem, checked: accessibilityGranted)
        setIndicator(inputItem, checked: inputGranted)
        inputItem.title = inputOptional ? "Input Monitoring (optional)" : "Input Monitoring"
        setIndicator(finderItem, checked: finderGranted && !authorizing)
        switch (authorizing, finderState) {
        case (true, _): finderItem.title = "Finder (checking…)"
        case (false, .denied): finderItem.title = "Finder (denied)"
        default: finderItem.title = "Finder"
        }
        refreshKeyboardStatus()
        let live = tapHealthy
        let required = accessibilityGranted && (!enabled || live) && finderGranted && !authorizing
        setIndicator(permissionsItem, checked: required)
    }
    private func refreshLoginItem() {
        let state = SMAppService.mainApp.status
        setIndicator(loginItem, checked: state == .enabled)
        loginItem.title = state == .requiresApproval ? "Launch at Login (Approval Needed)" : "Launch at Login"
    }

    // Silent status check; it never shows a prompt and never blocks navigation.
    private func refreshFinderAccess() {
        guard !finderCheckPending, !authorizing else { return }
        finderCheckPending = true
        authQueue.async { [weak self] in
            let state = finderAccess(ask: false)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.finderCheckPending = false
                    if self.finderState != state { self.finderState = state; self.refreshMenu() }
                }
            }
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled:
                try service.unregister()
            case .requiresApproval:
                SMAppService.openSystemSettingsLoginItems()
            case .notRegistered, .notFound:
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            @unknown default:
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            activateForAlert()
            let alert = NSAlert()
            alert.messageText = "Could not change Launch at Login"
            alert.informativeText = error.localizedDescription + "\nMove Quick Loop to Applications and try again, or review Login Items in System Settings."
            alert.addButton(withTitle: "Open Login Items")
            alert.addButton(withTitle: "OK")
            if alert.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
        }
        refreshLoginItem()
    }

    @objc private func hideMenuBarIcon() {
        activateForAlert()
        let alert = NSAlert()
        alert.messageText = "Hide Quick Loop?"
        alert.informativeText = "Quick Loop will keep running. To restore its icon, open Quick Loop again from Applications or Spotlight. You can also open quickloop-show://menu."
        alert.addButton(withTitle: "Hide")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        revealRequested = false
        prefs.set(true, forKey: "menuBarHidden")
        status.isVisible = false
    }

    private func showMenuBarIcon() {
        revealRequested = true
        prefs.set(false, forKey: "menuBarHidden")
        guard let status else { return }
        status.isVisible = true
        installTap()
        refreshMenu()
    }

    // A normal user-initiated reopen reveals the icon without creating another
    // process. A fresh launch (including at login) retains the hidden preference.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMenuBarIcon()
        return false
    }

    // Explicit fallback for menu-bar-only apps if Launch Services does not send
    // the reopen event. The URL has no navigation, filesystem, or shell actions.
    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: { $0.scheme?.lowercased() == "quickloop-show" && $0.host?.lowercased() == "menu" }) {
            showMenuBarIcon()
        }
    }

    @objc private func toggleEnabled() {
        enabled.toggle(); generation &+= 1
        prefs.set(enabled, forKey: "enabled"); finderRetryAfter = 0
        installTap(); refreshMenu()
        if !enabled { releaseFolderCache() }
    }
    @objc private func toggleViewer() {
        viewerEnabled.toggle()
        prefs.set(viewerEnabled, forKey: "viewerEnabled")
        if !viewerEnabled { viewer?.close(.disabled) }
        refreshMenu()
    }

    @objc private func toggleOverlay(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        prefs.set(!prefs.bool(forKey: key), forKey: key)
        viewer?.applyOverlaySettings()
        refreshMenu()
    }

    @objc private func toggleHideSidecars() {
        prefs.set(!prefs.bool(forKey: "hideSidecars"), forKey: "hideSidecars")
        refreshMenu()
    }

    @objc private func toggleDeletionConfirmation() {
        prefs.set(!prefs.bool(forKey: PhotoDeletion.skipConfirmationKey), forKey: PhotoDeletion.skipConfirmationKey)
        refreshMenu()
    }

    // Delete is handled only with a single image selected and Quick Look open.
    // Capture the target before showing a dialog; never reread a different file
    // as the deletion target after confirmation.
    private func interceptDelete(_ event: CGEvent) -> Bool {
        guard viewer?.isKey != true,
              event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
              quickLookIsOpen(), let file = finderSelectedViewerFile() else { return false }
        if deletingPhoto || event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
        guard !busy, let target = try? PhotoTrashTarget(file) else { return true }
        generation &+= 1
        deletingPhoto = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.enabled, quickLookIsOpen(), finderSelectedViewerFile() == target.url else {
                    self.deletingPhoto = false
                    return
                }
                PhotoDeletion.confirm(target, parent: nil) { [weak self] confirmed in
                    guard let self else { return }
                    guard confirmed else { self.deletingPhoto = false; return }
                    self.worker.async { [weak self, cache = self.cache] in
                        var next: URL?
                        var failure: Error?
                        do {
                            cache.clear()
                            next = try cache.next(near: target.url, direction: 1)
                            try target.moveToTrash()
                            cache.clear()
                        } catch { failure = error }
                        let result = next
                        let problem = failure
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                guard let self else { return }
                                self.deletingPhoto = false
                                if let problem { PhotoDeletion.showError(problem); return }
                                if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == finderID,
                                   let result, result != target.url {
                                    self.revealInFinder(result, activate: false)
                                }
                            }
                        }
                    }
                }
            }
        }
        return true
    }

    // MARK: Viewer

    private func openViewer(_ file: URL, selection: PhotoSelection? = nil) {
        let grouped = selection != nil
        viewer?.close(.replaced)
        guard let controller = ViewerController(file: file, selection: selection, onClose: { [weak self] last, reason in
            guard let self else { return }
            self.viewer = nil
            self.viewerClosedAt = ProcessInfo.processInfo.systemUptime
            if !grouped {
                switch reason {
                case .user: self.revealInFinder(last, activate: true)
                case .otherApp, .disabled: self.revealInFinder(last, activate: false)
                case .replaced: break
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { malloc_zone_pressure_relief(nil, 0) }
        }, syncFinder: { [weak self] url in
            if !grouped { self?.revealInFinder(url, activate: false) }
        }) else { return }
        viewer = controller
        controller.present()
        prefs.set(selection?.count ?? 1, forKey: "lastViewerCount")
    }

    // Coalesced: only the newest request runs, so fast browsing never queues
    // a backlog of Finder selections.
    private func revealInFinder(_ url: URL, activate: Bool) {
        if activate, let finder = NSRunningApplication.runningApplications(withBundleIdentifier: finderID).first {
            finder.activate()
        }
        revealLock.lock()
        let idle = pendingReveal == nil
        pendingReveal = (url.path, activate || (pendingReveal?.activate ?? false))
        revealLock.unlock()
        guard idle else { return }
        revealQueue.async { [self] in
            while true {
                revealLock.lock()
                guard let job = pendingReveal else { revealLock.unlock(); return }
                revealLock.unlock()
                _ = script(revealScript, args: [job.path, job.activate ? "1" : "0"])
                revealLock.lock()
                if pendingReveal?.path == job.path && pendingReveal?.activate == job.activate { pendingReveal = nil }
                revealLock.unlock()
            }
        }
    }

    private func openPrivacy(_ anchor: String) {
        // These Settings anchors are best-effort and can change with macOS.
        let modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?" + anchor
        let legacy = "x-apple.systempreferences:com.apple.preference.security?" + anchor
        for address in [modern, legacy, "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"] {
            if let url = URL(string: address), NSWorkspace.shared.open(url) { return }
        }
    }
    private func watchPermissionChanges() {
        // Briefly refresh while the user grants permissions; no ongoing idle polling.
        permissionDeadline = Date().addingTimeInterval(120)
        guard permissionTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.permissionTick() }
        }
        permissionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func permissionTick() {
        installTap(); refreshFinderAccess(); refreshMenu()
        if Date() >= permissionDeadline || (AXIsProcessTrusted() && finderGranted) {
            permissionTimer?.invalidate(); permissionTimer = nil
        }
    }
    @objc private func grantAccessibility() {
        if !AXIsProcessTrusted() {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        openPrivacy("Privacy_Accessibility")
        installTap(); refreshMenu(); watchPermissionChanges()
    }
    @objc private func grantInputMonitoring() {
        if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
        openPrivacy("Privacy_ListenEvent")
        installTap(); refreshMenu(); watchPermissionChanges()
    }
    @objc private func connectFinder() {
        guard !authorizing else { openPrivacy("Privacy_Automation"); return }
        authorizing = true; refreshMenu()
        // Shows the system Automation prompt only if the user has not decided yet;
        // Settings opens afterwards so it does not hide the prompt.
        authQueue.async { [weak self] in
            let state = finderAccess(ask: true)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.authorizing = false
                    self.finderState = state
                    self.finderRetryAfter = 0
                    if state == .granted { self.lastFinderEventOK = true }
                    self.refreshMenu()
                    self.openPrivacy("Privacy_Automation")
                    self.watchPermissionChanges()
                }
            }
        }
    }
    @objc private func quit() { NSApplication.shared.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) {
        cacheExpiry?.cancel()
        permissionTimer?.invalidate()
        tapRecoveryTimer?.invalidate()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        removeTap()
    }

    // The slow timer exists only while the tap is missing (for example when
    // Accessibility is granted after a login launch with a hidden icon).
    private func updateRecoveryTimer() {
        let needed = PhotoNavigation.needsRecoveryTimer(enabled: enabled, tapHealthy: tapHealthy)
        if !needed { tapRecoveryTimer?.invalidate(); tapRecoveryTimer = nil; return }
        guard tapRecoveryTimer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.installTap()
                if self.tapHealthy { self.refreshMenu() }
            }
        }
        timer.tolerance = 2
        tapRecoveryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func removeTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil
        busy = false
    }

    @objc private func reconnectKeyboard() {
        removeTap()
        installTap()
        refreshMenu()
        if enabled && !tapHealthy {
            if !AXIsProcessTrusted() { grantAccessibility() }
            else { grantInputMonitoring() }
        }
    }

    private func installTap() {
        defer { updateRecoveryTimer(); if keyboardStatus != nil { refreshKeyboardStatus() } }
        guard enabled, AXIsProcessTrusted() else { removeTap(); return }
        if let tap {
            if CFMachPortIsValid(tap) {
                if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
                if tapHealthy { return }
            }
            removeTap()
        }
        let mask = KeyboardRegistration.mask
        guard let newTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                // The run-loop source is on the main run loop.
                let consume = MainActor.assumeIsolated {
                    Unmanaged<Helper>.fromOpaque(context).takeUnretainedValue().shouldConsume(type: type, event: event)
                }
                return consume ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        guard let runSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0) else { CFMachPortInvalidate(newTap); return }
        tap = newTap; source = runSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runSource, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
    }

    // Returns true only for a navigation arrow that Quick Loop takes over.
    private func shouldConsume(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }; return false
        }
        guard type == .keyDown, enabled,
              event.getIntegerValueField(.eventSourceUserData) != replayTag else { return false }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let blocked: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        let afterSelectAll = selectAllGeneration == generation && !clicked(since: selectAllTime)
        selectAllGeneration = nil
        // Let Finder perform Select All. Do not ask AX to enumerate its rows
        // when the next key is Space, even if Finder has not painted them yet.
        if key == 0, event.flags.intersection(blocked) == .maskCommand, viewerEnabled,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier == finderID {
            generation &+= 1
            selectAllTime = ProcessInfo.processInfo.systemUptime
            selectAllGeneration = generation
            return false
        }
        if key == 51 || key == 117 { return interceptDelete(event) }
        if deletingPhoto, quickLookIsOpen(), (key == leftArrow || key == rightArrow || key == spaceKey) { return true }
        if key == spaceKey { generation &+= 1; return interceptSpace(event, afterSelectAll: afterSelectAll) }
        // Cancel an in-flight navigation on other input (including Escape).
        guard key == leftArrow || key == rightArrow else { generation &+= 1; return false }
        guard event.flags.intersection(blocked).isEmpty else { generation &+= 1; return false }
        // Cheap frontmost check before any Accessibility query.
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == finderID,
              quickLookIsOpen() else { generation &+= 1; return false }
        let now = ProcessInfo.processInfo.systemUptime
        // Keep at most one outstanding operation. Repeated input during a slow
        // Finder request is coalesced rather than forming a delayed backlog, but a
        // request that appears stuck never keeps swallowing arrows.
        if busy {
            if PhotoNavigation.shouldSwallowWhileBusy(busySince: busySince, now: now) { return true }
            generation &+= 1; busy = false
            NSLog("Quick Loop: navigation request timed out; passing arrows through.")
            return false
        }
        guard PhotoNavigation.canAttemptFinder(now: now, retryAfter: finderRetryAfter) else { return false }
        busy = true; busySince = now; requestID &+= 1
        let request = requestID
        cacheExpiry?.cancel(); cacheExpiry = nil
        let token = generation
        let direction = key == rightArrow ? 1 : -1
        worker.async { [weak self, cache] in
            let outcome = performNavigation(cache: cache, direction: direction) {
                DispatchQueue.main.sync {
                    MainActor.assumeIsolated { self?.isCurrent(token) ?? false }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finish(request: request, token: token, key: key, outcome: outcome) }
            }
        }
        return true
    }

    private func openGroup(token: UInt64) {
        guard let finder = NSWorkspace.shared.frontmostApplication, finder.bundleIdentifier == finderID else { return }
        let pid = finder.processIdentifier
        let started = ProcessInfo.processInfo.systemUptime
        worker.async { [weak self] in
            guard DispatchQueue.main.sync(execute: { self?.generation == token }) else { return }
            // Icon view virtualizes its children. Prefer the Finder selection,
            // including offscreen files, even when AX returns a nonempty list.
            let result = script(multiSelectionScript, timeout: 8)
            let primary = result.ok ? PhotoSelection(finderOutput: result.output) : nil
            let selection = primary ?? selectedPaths(pid: pid).flatMap { PhotoSelection(finderOutput: $0) }
            let method = primary != nil ? "Finder" : "AX"
            DispatchQueue.main.async { [weak self] in
                guard let self, self.enabled, self.viewerEnabled, self.generation == token,
                      !self.clicked(since: started), finderCanPreview(), !quickLookIsOpen() else { return }
                self.prefs.set("\(method) • \(selection?.count ?? 0) photos", forKey: "lastSelectionStatus")
                if let selection {
                    self.openViewer(selection.first, selection: selection)
                } else {
                    self.viewer?.close(.replaced)
                    self.replayKey(spaceKey)
                }
            }
        }
    }

    private func interceptSpace(_ event: CGEvent, afterSelectAll: Bool) -> Bool {
        let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        // Holding Space: the first press closed the viewer; its repeats must not
        // open Quick Look right after.
        if repeating, viewer == nil, ProcessInfo.processInfo.systemUptime - viewerClosedAt < 1 { return true }
        // While the viewer has the keyboard, Space reaches it and closes it.
        // If the user clicked back into Finder, Space opens the new selection.
        guard viewerEnabled, viewer?.isKey != true, !repeating,
              event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == finderID,
              !quickLookIsOpen() else { return false }
        if afterSelectAll {
            guard finderCanPreview() else { return false }
            openGroup(token: generation)
            return true
        }
        guard let pick = finderPick() else {
            // Space on something else in Finder goes to Quick Look; the viewer
            // must not stay floating over it.
            if let open = viewer { DispatchQueue.main.async { MainActor.assumeIsolated { open.close(.replaced) } } }
            return false
        }
        switch pick {
        case .multiple:
            openGroup(token: generation)
            return true
        case .single(let file):
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.openViewer(file) }
            }
            return true
        }
    }

    private func isCurrent(_ token: UInt64) -> Bool {
        enabled && generation == token && quickLookIsOpen()
    }

    private func recordFinderSuccess() {
        finderRetryAfter = 0
        if !lastFinderEventOK { lastFinderEventOK = true; refreshMenu() }
    }

    private func recordFinderFailure() {
        finderRetryAfter = ProcessInfo.processInfo.systemUptime + 2
        lastFinderEventOK = false
        NSLog("Quick Loop: Finder request failed; check Automation permission. Retrying is available after two seconds.")
        refreshFinderAccess()
        refreshMenu()
    }

    private func releaseFolderCache() {
        cacheExpiry?.cancel(); cacheExpiry = nil
        worker.async { [cache] in
            cache.clear()
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func scheduleCacheExpiry() {
        cacheExpiry?.cancel()
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cacheExpiry = nil
                self.releaseFolderCache()
            }
        }
        cacheExpiry = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: task)
    }

    private func finish(request: UInt64, token: UInt64, key: Int64, outcome: NavigationOutcome) {
        // A newer request may have replaced a timed-out one; only it clears busy.
        if request == requestID { busy = false }
        scheduleCacheExpiry()
        switch outcome.finder {
        case .reached: recordFinderSuccess()
        case .failed: recordFinderFailure()
        case .none: break
        }
        guard outcome.replay, enabled, generation == token, quickLookIsOpen() else { return }
        // Forward only the suppressed navigation key; never replay it into a
        // different foreground application or after Quick Look was closed.
        replayKey(key)
    }

    private func replayKey(_ key: Int64) {
        for down in [true, false] {
            if let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: down) {
                event.setIntegerValueField(.eventSourceUserData, value: replayTag)
                event.post(tap: .cgSessionEventTap)
            }
        }
    }
}

let app = NSApplication.shared
private let helper = MainActor.assumeIsolated { Helper() }
app.setActivationPolicy(.accessory)
app.delegate = helper
app.run()
