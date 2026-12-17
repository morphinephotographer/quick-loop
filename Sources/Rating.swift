import Foundation
import ImageIO

// Star ratings in Adobe XMP sidecars (IMG_0001.CR3 -> IMG_0001.xmp, xmp:Rating 0...5).
// This is the convention Lightroom Classic, Bridge/Camera Raw and Capture One read
// for proprietary RAW files. Existing sidecars are edited surgically: only the
// rating value changes, every other byte (develop settings, keywords, history)
// is preserved, and the result is validated before it replaces the file.
enum XMPRating {
    static let namespace = "http://ns.adobe.com/xap/1.0/"
    static let range = 0...5

    enum Failure: Error, Equatable {
        case invalidRating, unreadableSidecar, noDescription, validationFailed
    }

    static func sidecarURL(for file: URL) -> URL {
        // Preserve legacy RAW sidecars. A companion JPG or DNG must never
        // overwrite the camera file's rating or development settings.
        let base = PhotoNavigation.cameraRAW.contains(file.pathExtension.lowercased())
            ? file.deletingPathExtension() : file
        return base.appendingPathExtension("xmp")
    }

    // MARK: Parsing

    private static func escapeRegex(_ s: String) -> String { NSRegularExpression.escapedPattern(for: s) }

    // Prefix bound to the XMP basic namespace (usually "xmp", older files "xap").
    static func prefix(in xmp: String) -> String? {
        let pattern = "xmlns:([A-Za-z_][\\w.-]*)\\s*=\\s*[\"']" + escapeRegex(namespace) + "[\"']"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: xmp, range: NSRange(xmp.startIndex..., in: xmp)),
              let r = Range(m.range(at: 1), in: xmp) else { return nil }
        return String(xmp[r])
    }

    private static func attributeRegex(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "(\\s" + escapeRegex(p) + ":Rating\\s*=\\s*)([\"'])(-?\\d+)\\2")
    }
    private static func elementRegex(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "(<" + escapeRegex(p) + ":Rating>\\s*)(-?\\d+)(\\s*</" + escapeRegex(p) + ":Rating>)")
    }

    static func rating(inXMP xmp: String) -> Int? {
        guard let p = prefix(in: xmp) else { return nil }
        let ns = NSRange(xmp.startIndex..., in: xmp)
        if let m = attributeRegex(p).firstMatch(in: xmp, range: ns), let r = Range(m.range(at: 3), in: xmp) { return Int(xmp[r]) }
        if let m = elementRegex(p).firstMatch(in: xmp, range: ns), let r = Range(m.range(at: 2), in: xmp) { return Int(xmp[r]) }
        return nil
    }

    // MARK: Editing

    static func newSidecar(rating: Int) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Quick Loop">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="\(namespace)"
           xmp:Rating="\(rating)"/>
         </rdf:RDF>
        </x:xmpmeta>

        """
    }

    static func updating(_ existing: String?, rating: Int) throws -> String {
        guard range.contains(rating) else { throw Failure.invalidRating }
        guard let xmp = existing, !xmp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return try validated(newSidecar(rating: rating), rating: rating)
        }
        let ns = NSRange(xmp.startIndex..., in: xmp)
        if let p = prefix(in: xmp) {
            let attr = attributeRegex(p)
            if attr.firstMatch(in: xmp, range: ns) != nil {
                let out = attr.stringByReplacingMatches(in: xmp, range: ns, withTemplate: "$1$2\(rating)$2")
                return try validated(out, rating: rating)
            }
            let elem = elementRegex(p)
            if elem.firstMatch(in: xmp, range: ns) != nil {
                let out = elem.stringByReplacingMatches(in: xmp, range: ns, withTemplate: "$1\(rating)$3")
                return try validated(out, rating: rating)
            }
        }
        // No rating yet: add it as an attribute of the first rdf:Description,
        // declaring the namespace there if the document does not bind it.
        guard let re = try? NSRegularExpression(pattern: "<rdf:Description\\b"),
              let m = re.firstMatch(in: xmp, range: ns),
              let start = Range(m.range, in: xmp) else { throw Failure.noDescription }
        let p = prefix(in: xmp) ?? "xmp"
        let declaration = prefix(in: xmp) == nil ? "\n   xmlns:xmp=\"\(namespace)\"" : ""
        var out = xmp
        out.insert(contentsOf: declaration + "\n   \(p):Rating=\"\(rating)\"", at: start.upperBound)
        return try validated(out, rating: rating)
    }

    // The edit must stay well-formed XML, and an independent XMP parser (ImageIO)
    // must read back exactly the requested rating; otherwise nothing is written.
    static func validated(_ xmp: String, rating: Int) throws -> String {
        guard (try? XMLDocument(xmlString: xmp, options: [])) != nil,
              Self.rating(inXMP: xmp) == rating,
              let data = xmp.data(using: .utf8),
              let meta = CGImageMetadataCreateFromXMPData(data as CFData),
              let value = CGImageMetadataCopyStringValueWithPath(meta, nil, "xmp:Rating" as CFString) as String?,
              Int(value) == rating else { throw Failure.validationFailed }
        return xmp
    }

    // MARK: Files

    // Rating of a photo: sidecar first (what Lightroom/Bridge/Capture One write),
    // otherwise an in-camera rating embedded in the RAW's own XMP, otherwise 0.
    static func read(for file: URL) -> Int {
        let sidecar = sidecarURL(for: file)
        if let data = try? Data(contentsOf: sidecar), let xmp = String(data: data, encoding: .utf8),
           let value = rating(inXMP: xmp) {
            return min(max(value, 0), 5)
        }
        if let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let meta = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
           let value = CGImageMetadataCopyStringValueWithPath(meta, nil, "xmp:Rating" as CFString) as String?,
           let n = Int(value) {
            return min(max(n, 0), 5)
        }
        return 0
    }

    // `hide` sets the Finder "hidden" flag (UF_HIDDEN) on the sidecar. The file
    // keeps its name and place next to the RAW, so Lightroom, Bridge and
    // Capture One still pair it with the photo, but Finder does not list it
    // (⌘⇧. shows hidden files). An atomic replace creates a new file, so the
    // flag is set again after every write.
    static func write(_ rating: Int, for file: URL, hide: Bool = false) throws {
        let sidecar = sidecarURL(for: file)
        defer { if hide { setHidden(sidecar) } }
        var existing: String?
        if FileManager.default.fileExists(atPath: sidecar.path) {
            let data = try Data(contentsOf: sidecar)
            guard let text = String(data: data, encoding: .utf8) else { throw Failure.unreadableSidecar }
            existing = text
        }
        let updated = try updating(existing, rating: rating)
        if updated == existing { return }
        // Atomic replace in the same folder; a failure leaves the old sidecar intact.
        try Data(updated.utf8).write(to: sidecar, options: .atomic)
    }

    // Hides every sidecar in `folder` that belongs to a photo there (same base
    // name, any case), including sidecars Lightroom, Bridge or Capture One wrote
    // or rewrote without the flag. Only the Finder flag changes: no content, no
    // modification date, so other apps do not see a metadata change. Returns
    // the number of files newly hidden.
    @discardableResult
    static func hideSidecars(inFolder folder: URL, isPhoto: (String) -> Bool) -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return 0 }
        var photoBases = Set<String>()
        for name in names where isPhoto(name) {
            photoBases.insert(name.lowercased())
            photoBases.insert((name as NSString).deletingPathExtension.lowercased())
        }
        var count = 0
        for name in names where (name as NSString).pathExtension.lowercased() == "xmp"
            && photoBases.contains((name as NSString).deletingPathExtension.lowercased()) {
            let url = folder.appendingPathComponent(name)
            if !isHidden(url) { setHidden(url); count += 1 }
        }
        return count
    }

    static func setHidden(_ url: URL, _ hidden: Bool = true) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var target = url
        var values = URLResourceValues()
        values.isHidden = hidden
        try? target.setResourceValues(values)
    }

    static func isHidden(_ url: URL) -> Bool {
        var target = url
        target.removeAllCachedResourceValues()
        return (try? target.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true
    }
}
