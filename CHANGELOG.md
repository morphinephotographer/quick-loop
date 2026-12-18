# Changelog

## 0.2.15

- Show the app version and creator in the menu header.

## 0.2.14

- Refresh navigation if the next photo disappears after prefetch.
- Select multiple images or press Command-A in Finder, then press Space to cycle through selected photos only. Folders are skipped. A single selected image retains folder navigation.
- Read the entire Finder selection before trying Accessibility, which may return only visible icons. Keep group selection intact on close.
- Request keyboard events independently of mouse events and check the actual keyboard registration. Use Permissions to reconnect.
- Keep deletion and wrap-around inside the selected group.

## 0.2.8

- Switch between Loop and Infinity in Menu Bar Icon. The choice persists across launches.
- Keep new preview requests separate from cancelled loads during rapid navigation.
- Handle missing displays safely and add tests for icons, previews and viewer controls.

## 0.2.7

- Space opens all supported photos in the viewer. Arrows and Trash use one mixed-format sequence.
- Keep camera RAW ratings in IMG.xmp and companion ratings in IMG.JPG.xmp or IMG.dng.xmp.

- Ignore Delete until a preview is displayed and prevent stale XMP reads from replacing new ratings.

## 0.2.6

- Backspace/Delete and forward Delete move the current image to Trash in the RAW viewer and Finder Quick Look.
- Confirmation can be suppressed and restored from the menu. Repeat key presses are ignored.
- Preserve XMP sidecars, validate file identity after confirmation, and keep the current image on failure.

## 0.2.5

- Menu bar: the status item now has a variable width. A square item squeezed the wider handwritten "loop" and cut the entry stroke of the "l" and the tail of the "p".
- **Open with …** no longer brings Finder back over the app it just opened.
- Rating keys 0–5 also work on keyboard layouts where digits need Shift (for example French AZERTY).
- Shutter speeds of 0.4 s and 0.6 s are shown as 0.4" and 0.6" instead of 1/2.
- `build.sh` accepts `OUT_DIR=<folder>` for the DMG and ZIP.

## 0.2.4

- New app icon: the white "loop" artwork, fitted to the standard macOS icon grid (824 px plate in 1024) with every size from 16 to 1024 px.
- New menu bar icon: the handwritten "loop" traced from the app icon with the full entry stroke of the "l" and exit stroke of the "p", 33 × 18 pt, as a template image so it follows light and dark menu bars.

## 0.2.3

- White balance in kelvin: as-shot colour temperature from the macOS RAW engine (`CIRAWFilter.neutralTemperature`), rounded to 50 K, computed off the image path and filled in after the image. Shown for all nine test formats (NEF, ARW, CR2, CR3, DNG, RW2, 3FR, IIQ, RAF).
- Sidecar hiding now covers the whole folder: XMP files written or rewritten by Lightroom, Bridge or Capture One, which have no hidden flag, are hidden when the viewer shows the folder. Only the flag changes; content and modification date are kept. Unrelated XMP files (no photo with the same name) are left alone.
- Fixes: the floating viewer stayed over other apps after switching away; it now closes like Quick Look. Closing because of an app switch no longer pulls Finder back to the front. Space in Finder on another RAW while the viewer is open (after clicking into Finder) opens that file instead of system Quick Look on top of the viewer. Space on a non-RAW file closes the viewer and goes to Quick Look. Holding Space no longer reopens Quick Look right after the viewer closes. A replaced viewer no longer moves Finder's selection back to its file.

## 0.2.2

- Viewer info panel: RGB histogram (64 bins, from the displayed preview, about 0.5 ms), shutter, aperture, ISO and white-balance mode, in a see-through panel with the stars below. CR3 ISO is read from `ISOSpeed` when `ISOSpeedRatings` is missing.
- Menu toggles: **Show Histogram**, **Show Shooting Info**, **Show Rating** (all on by default); they apply to an open viewer immediately. Without the histogram and the shooting info, the stars stay in the corner.
- The star pill is see-through instead of a frosted material.

## 0.2.1

- Rating sidecars are hidden in Finder (hidden flag) but keep their name and place next to the RAW, so Lightroom, Bridge and Capture One still pair them. The flag is set again after every atomic rewrite. Toggle: **Hide XMP Files in Finder** (on by default).
- README: Capture One needs *Prefer Sidecar XMP over Embedded Metadata*, because most cameras embed a rating of 0 in the RAW.

## 0.2.0

New
- Quick Loop viewer for camera RAW files. Space on one selected RAW in Finder opens a Quick Look-style window instead of Quick Look. It shows the embedded preview at screen size first, refines small previews with a developed image, decodes neighbours ahead, navigates with the arrows and wraps. DNG and non-RAW files keep using Quick Look.
- Star ratings: 1–5 and 0 (clear) on the keyboard, or clickable stars at the top right. They are written to Adobe-convention XMP sidecars (`xmp:Rating`) that Bridge, Lightroom Classic and Capture One read. Existing sidecars are edited surgically and validated before an atomic replace.
- Menu item **Quick Loop Viewer for RAW** (on by default) switches back to the standard Quick Look.

Measured (M1 Pro, 3024 px screen, release build, file cache warm; median of 3): time to the first image is 22–250 ms depending on the camera. Developing the RAW instead takes 150–1600 ms, for example 1.6 s for RAF and 1.4 s for 3FR. Arrows to an already decoded neighbour only swap the image.

## 0.1.12

Reliability
- Finder Automation status now uses the non-prompting `AEDeterminePermissionToAutomateTarget` check instead of sending an Apple event at launch. Clicking **Permissions → Finder** shows the system prompt only if the user has not decided yet, then opens Automation settings. Denied is shown as "Finder (denied)".
- Permission requests run on their own queue. Previously a pending Finder prompt (up to 90 s) blocked navigation, because it shared the navigation queue and set a gate on the event tap.
- A vanished or renamed file during navigation is no longer treated as a Finder failure. Before, it triggered the 2 s backoff and cleared the Finder check. The select script now returns `missing`, and the cache rescans once.
- Fail-open watchdog: if a navigation request appears stuck for 6 s, arrows pass through to Finder again instead of being swallowed.
- Sleep/wake, screen wake and fast user switching now reinstall the tap and drop stale state.
- The 5-second tap health timer runs only while the tap is missing (for example, Accessibility granted late after a login launch). With a healthy tap there are no idle timers. Recovery after a late permission grant still works with the icon hidden (regression from 0.1.9).
- Arrows are never taken while a Finder text field (rename, search, Go to Folder) has focus. The Quick Look check has a 150 ms total time budget on the event-tap path.
- Launching a second copy (for example a new build while an old one runs) asks to quit the other copy, so there are never two taps or two icons.

Correctness
- **Permissions** has its green check when the required permissions are satisfied: Accessibility, Finder, and Input Monitoring only if the tap cannot work without it. Before, it required Input Monitoring even though the menu labeled it optional, so it could never turn green on a typical setup.

Performance
- Folder scanning uses `readdir` and `fstatat` instead of `FileManager` URL enumeration. The cache holds up to 65,536 names (about 2 MiB estimated). It is invalidated by the folder's inode and modification time, so it always sees additions, deletions and renames, and it is still released 3 s after the last arrow.
  Measured on an M1 Pro with a release build (per arrow, after the first):
  - 10,000 files: 140 ms → 7.8 ms
  - 50,000 files: 727 ms → 39 ms
  - 50,000 files, first arrow: 732 ms → 167 ms
- Freed heap pages are returned to the system after the cache is released and after the menu closes (`malloc_zone_pressure_relief`).
- The osascript timeout no longer keeps the finished `Process` alive.

Build and packaging
- Universal binary (arm64 + x86_64), deployment target macOS 13.0, Swift 6 language mode with no warnings, dead-code stripping and symbol stripping.
- `build.sh` creates `QuickLoop-<version>.dmg` (app plus an Applications link) and `QuickLoop-<version>-app.zip` in `~/Downloads`. It never overwrites an existing file. Both archives are verified: ZIP extraction plus signature check, DMG `hdiutil verify`, mount, signature check and binary comparison.
- Permissions survive rebuilds: `build.sh` signs with a stable keychain certificate (Developer ID Application, else Apple Development) instead of an ad-hoc signature, whose hash-based requirement changed on every build. `SIGN_IDENTITY` overrides the choice; `-` forces ad-hoc.
- `memory.sh` reports footprint in bytes, MB and MiB with a pass/fail line for the 15 MB target.
- Licensed under MIT (LICENSE). The license is shipped inside the app and the DMG, and Info.plist has a copyright string.
- Tests: 99 counted checks (up from 43).

## Earlier notes (0.1.8–0.1.11)

### 0.1.8 audit notes

- Builds in a staging directory, validates Info.plist, runs tests and verifies signing before replacing an earlier build.
- Releases the event tap when disabled or authorization is revoked; restores a valid disabled tap when re-enabled or the menu is opened. Pending navigation is invalidated on foreground application changes and incompatible shortcuts.
- Uses a monotonic cache clock; avoids an integer-overflow edge case in navigation; a one-photo folder loops to itself rather than falling through to adjacent non-photo items. Unexpected Finder script replies are treated as navigation failures.
- Preserves the 0.1.7 icon resources byte-for-byte, the 16-point menu icon, compact menu, and bundle identifier.
- 26 navigation assertions passed on Linux. Swift syntax parsing, shell syntax, plist and icon integrity checks also passed. The macOS-specific source was not compiled or run because the macOS SDK and Finder are not available in this environment. Real permission prompts, green indicators, keyboard event timing, and Quick Look integration still require Mac acceptance tests. The build script runs navigation tests and macOS signature verification locally.


### 0.1.9 — Login and menu visibility

- Launch at Login uses `SMAppService.mainApp` on macOS 13+. Its green check is shown only for the real `.enabled` state. If macOS requires approval, selecting the item opens Login Items in System Settings. Install the app in Applications before registering it, so its path is stable. An ad-hoc signature may affect registration or authorization; inspect any system error rather than assuming registration succeeded.
- Hide Menu Bar Icon hides the status item without stopping navigation or changing Enabled. The hidden preference survives restarts and a fresh launch at login. Opening the already running app again should deliver a reopen event and restore the status item. If that doesn't work, run `open 'quickloop-show://menu'` in Terminal (or first open the installed app by path); the registered URL handler can only restore the menu icon. If an older copy is running, quit it first. Before uninstalling, disable Launch at Login.
- The build script creates a signed, architecture-native `.app`, runs tests, verifies its signature, packages it into `~/Downloads/QuickLoop-0.1.9-app.zip` (with a numeric suffix if that name already exists), tests the ZIP and verifies the extracted application's signature. This is an ad-hoc local build, not a notarized distribution. The source ZIP itself does not contain a compiled .app.
- Additional Mac acceptance tests: toggle Login at Login on/off and compare the green check with System Settings; handle approval-needed state; log out/in with icon hidden and verify navigation works; reopen the running app using Finder/Spotlight; repeat using the URL fallback; verify the existing icon, permissions and navigation. Extract the generated app ZIP and confirm it opens. These platform-specific tests were not executable in the Linux environment.

### 0.1.10 — navigation recovery

- A failed Finder verification no longer disables navigation indefinitely. The next eligible arrow can retry the real Finder request; failures have a two-second backoff. Startup checks use a shorter timeout.
- Event tap is rechecked on Finder activation and every five seconds while Enabled; hiding the menu icon does not affect recovery.
- Console messages distinguish Finder request failures from folder enumeration failures. For example, use `log show --last 5m --predicate 'process == "QuickLookHelper"' --style compact` to inspect failures. No paths or photo contents are intentionally logged by these messages.
- Quit all earlier copies before testing. Verify Accessibility and Automation for the current app location, and Files and Folders access for the photo location if needed. For stable permissions and login items, use one copy in Applications.
- 32 portable assertions (navigation and retry timing); macOS-specific event delivery, permissions and Finder integration still require testing on a Mac. A successful build creates the compiled app ZIP in Downloads using the current version.

### 0.1.11 — bounded memory

- Replaced persistent URL/resource-metadata cache with at most 1024 filenames and 128 KiB of UTF-8 filename payload (not a bound on the full process or even exact cache allocation size).
- Releases retained folder data after three seconds of idle navigation, on leaving Finder, and on disabling the helper. The cache expires for reuse after two seconds. Large directories use a streaming neighbour scan and do not retain the list; scanning a large directory can be slower than an unbounded cache.
- On macOS each directory entry is processed in an autorelease pool. The application still uses the same Finder automation, event tap recovery, settings, icons, and packaging procedure.
- `bash test.sh`: navigation and retry tests plus 11 additional bounded-cache and large-folder checks.
- `bash memory.sh`: reports RSS and, where available, physical footprint for the one running Quick Loop process on macOS. Check after launch/permissions settle, after navigating a large folder, and again after 30 seconds of inactivity. The target is no more than 15 MB in idle (15,000,000 bytes, about 14.31 MiB), not a verified hard limit. AppKit/framework allocations, macOS versions and transient operations may exceed it. Physical footprint and RSS are not interchangeable, and transient osascript child processes are not included in the main process measurement. No macOS SDK is available in the source test environment.
