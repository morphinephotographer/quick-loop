<p align="center"><img src="docs/icon.png" width="128" height="128" alt="Quick Loop icon"></p>

<h1 align="center">Quick Loop</h1>

<p align="center">
<b>English</b> · <a href="README.ru.md">Русский</a> · <a href="README.uk.md">Українська</a>
</p>

<p align="center">
Cull photos in Finder on macOS. Browse a mixed folder in a loop, rate shots and move rejects to Trash.
</p>

<p align="center">
<a href="https://github.com/morphinephotographer/quick-loop/releases/latest"><b>Download</b></a> · macOS 13 or later · Apple silicon and Intel · MIT License
</p>

---

## Features

- **Folder order.** Photos appear in ascending name order. The last photo wraps to the first and vice versa.
- **Photo viewer.** Press Space on a supported image. Arrows loop through the entire folder, including both files in RAW + JPEG pairs. Ratings for JPEG, DNG and other non-camera formats use separate files such as `IMG.JPG.xmp`. External editors may ignore these ratings.
- **Star ratings.** Press 1–5 to rate and 0 to clear, or click the stars at the top right. Camera RAW ratings go to standard XMP sidecars (`IMG_0001.CR3` → `IMG_0001.xmp`), which Lightroom Classic, Bridge, Camera Raw and Capture One read.
- **Shooting info.** Toggle the RGB histogram and available exposure data. Supported RAW files also show white balance in kelvin.
- **Formats.** JPEG, HEIC/HEIF, PNG, TIFF, WebP, AVIF, GIF, BMP, PSD, JPEG 2000, JPEG XL, DNG, RAF, ARW, CR2, CR3, NEF, RW2, ORF, PEF, 3FR, IIQ…
- **Private and light.** No network access, no telemetry, no third-party code, no private APIs. About 12 MB of memory when idle.

## Install

1. Download [QuickLoop-0.2.15.dmg](https://github.com/morphinephotographer/quick-loop/releases/download/v0.2.15/QuickLoop-0.2.15.dmg).
2. Drag **Quick Loop** to **Applications**.
3. The app is not notarized by Apple, so the first launch is blocked. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**, or Control-click the app and choose **Open**.
4. Click the **Loop / ∞** icon in the menu bar → **Permissions** and grant:
   - **Accessibility** (required): reads the Finder selection and the arrow and Space keys.
   - **Finder** automation (required): moves the Finder selection.
   - **Input Monitoring**: only needed if macOS asks for it.

The release build is ad-hoc signed. After an update, macOS may ask for the permissions again. If so, remove the old Quick Loop entries in Privacy & Security first.

## Use

| Where | Key | Action |
|---|---|---|
| Finder Quick Look | ← / → | Previous / next photo in the folder, wrapping |
| Finder | Space on a photo | Open the Quick Loop viewer |
| Viewer | ← → ↑ ↓ | Previous / next photo |
| Quick Loop / Quick Look | Delete, Fn+Delete | Move only the current photo to Trash |
| Viewer | 1 – 5, 0 | Set the rating, 0 clears it |
| Viewer | Option-Space | Fill the screen |
| Viewer | Space, Esc, ⌘W | Close (a group stays selected) |

Select multiple items (or press ⌘A), then press Space. The viewer loops through selected photos in natural filename order, skipping folders and other files. Closing preserves the group selection. With one file selected, arrows still browse the folder.

The viewer toolbar has **Open with …** and **Share**, as in Quick Look.
### Deleting photos

Press Backspace/Delete or forward Delete while viewing a photo in the Quick Loop viewer or Finder Quick Look. Quick Loop moves only the current image to Trash, then selects the next image. XMP sidecars are kept. The confirmation offers **Don't ask again**; restore confirmations with **Confirm Before Deleting** in the menu. Holding the key does not delete additional images. If the volume cannot move the image to Trash, an error is shown; there is no permanent-delete fallback.


### Menu

- **Enabled**: switch Quick Loop on or off.
- **Quick Loop Photo Viewer** — Turn off to use standard Quick Look.
  - **Show Histogram**, **Show Shooting Info**, **Show Rating**: the parts of the info panel. With the histogram and the info off, the stars sit alone in the corner.
  - **Hide XMP Files in Finder**: hide rating sidecars (on by default).
- **Menu Bar Icon** — Choose the handwritten Loop or the compact Infinity (∞) symbol. The change takes effect immediately and is remembered.
- **Launch at Login**, **Permissions**, **Hide Menu Bar Icon**, **Quit**.

## Ratings in other apps
The following instructions apply to camera RAW sidecars such as `IMG.xmp`.

Only the rating value changes in an existing sidecar: develop settings, keywords and history are kept byte for byte, and the RAW file itself is never written.

- **Bridge / Camera Raw** read the sidecar directly.
- **Lightroom Classic** reads it on import. For photos already in a catalog, use *Metadata → Read Metadata from Files*.
- **Capture One** prefers the metadata embedded in the RAW by default, which is usually a rating of 0. In *Settings → Image → Metadata*, turn on **Prefer Sidecar XMP over Embedded Metadata** and set **Auto Sync Sidecar XMP** to **Load**. For images already in a catalog or session, select them and choose *Image → Load Metadata*.

### Hidden XMP files

Sidecars must stay next to the RAW with the same name, because that is the only place these apps look for them. Quick Loop sets Finder's *hidden* flag on them instead: the sidecar Quick Loop writes, and every XMP file in a folder you open in the viewer that matches a photo, including sidecars written by Lightroom or Capture One. Only the flag changes; the content and modification date stay the same. Press ⌘⇧. in Finder to show hidden files.

### White balance

The kelvin value is the as-shot colour temperature as the macOS RAW engine (the one Photos and Preview use) interprets it, rounded to 50 K. Lightroom and Capture One use their own camera profiles, so their "As Shot" value can differ by a few hundred kelvin. The value appears shortly after the image, and the first photo from a new camera model takes a few seconds.

## Limitations

- Order is Finder's *Name* sort, ascending. Other sort orders, groups, search results and Recents are not reproduced.
- The Quick Look window is recognised by an accessibility attribute that Apple does not document. It may change in a future macOS.
- When in doubt (a text field, a folder, a slow answer), Quick Loop passes the key to Finder unchanged.
- Preview availability depends on macOS ImageIO. The histogram represents the displayed preview. Delete is disabled in the viewer until the current image loads.

## Build from source

Requires Xcode or the Command Line Tools.

```sh
bash test.sh                     # logic checks
bash build.sh                    # dist/Quick Loop.app plus a DMG and ZIP in ~/Downloads
SIGN_IDENTITY=- bash build.sh    # ad-hoc signature
OUT_DIR=release bash build.sh    # put the DMG and ZIP in ./release
bash memory.sh                   # memory use of the running copy
```

`build.sh` signs with a Developer ID or Apple Development certificate from your keychain if there is one, so macOS keeps the permissions across rebuilds.

See [CHANGELOG.md](CHANGELOG.md) for what changed in each version.

## License

[MIT](LICENSE) © 2026 Morphine
