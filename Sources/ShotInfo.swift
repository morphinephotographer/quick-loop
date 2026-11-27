import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// Shooting data shown in the viewer: shutter, aperture, ISO and white balance.
// Exposure comes from EXIF; the white-balance mode or preset from EXIF and the
// Canon/Nikon maker notes ImageIO exposes; the as-shot colour temperature in
// kelvin from the macOS RAW engine (see `asShotKelvin`).
struct ShotInfo: Equatable, Sendable {
    var shutter: String?
    var aperture: String?
    var iso: String?
    var whiteBalance: String?
    var kelvin: Int?

    var exposureLine: String {
        [shutter, aperture, iso].compactMap { $0 }.joined(separator: "   ")
    }
    // "WB 5450 K · Auto", "WB 5450 K", or "WB Auto" until the kelvin value is known.
    var whiteBalanceLine: String? {
        let mode = whiteBalance == "Manual" && kelvin != nil ? nil : whiteBalance
        switch (kelvin, mode) {
        case let (k?, m?): return "WB \(k) K · \(m)"
        case let (k?, nil): return "WB \(k) K"
        case let (nil, m?): return "WB " + m
        default: return nil
        }
    }

    // As-shot white balance in kelvin, as the macOS RAW engine (Photos, Preview)
    // interprets the camera's white-balance data, rounded to 50 K. Lightroom and
    // Capture One use their own camera profiles, so their "As Shot" value can
    // differ by a few hundred kelvin. Costs 70-130 ms per file (about 5 s for
    // the first file of each camera model in a session), so callers run it on
    // a background queue, never on the image path.
    static func asShotKelvin(_ url: URL) -> Int? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        return roundKelvin(Double(filter.neutralTemperature))
    }

    static func roundKelvin(_ value: Double) -> Int? {
        guard value.isFinite, (1500...50000).contains(value) else { return nil }
        return Int((value / 50).rounded()) * 50
    }

    init(shutter: String? = nil, aperture: String? = nil, iso: String? = nil, whiteBalance: String? = nil, kelvin: Int? = nil) {
        self.shutter = shutter; self.aperture = aperture; self.iso = iso; self.whiteBalance = whiteBalance; self.kelvin = kelvin
    }

    init(properties: [String: Any]) {
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        shutter = Self.number(exif[kCGImagePropertyExifExposureTime as String]).flatMap(Self.formatShutter)
        aperture = Self.number(exif[kCGImagePropertyExifFNumber as String]).flatMap(Self.formatAperture)
        let isoValue = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Any])?.first.flatMap(Self.number)
            ?? Self.number(exif[kCGImagePropertyExifISOSpeed as String])
            ?? Self.number(exif[kCGImagePropertyExifRecommendedExposureIndex as String])
        iso = isoValue.flatMap { $0 > 0 ? "ISO \(Int($0.rounded()))" : nil }
        let nikon = properties[kCGImagePropertyMakerNikonDictionary as String] as? [String: Any]
        let canon = properties[kCGImagePropertyMakerCanonDictionary as String] as? [String: Any]
        whiteBalance = Self.formatNikonMode(nikon?["WhiteBalanceMode"] as? String)
            ?? Self.number(canon?["WhiteBalanceIndex"]).flatMap { Self.canonPresets[Int($0)] }
            ?? Self.number(exif[kCGImagePropertyExifWhiteBalance as String]).flatMap { [0: "Auto", 1: "Manual"][Int($0)] }
    }

    static func read(_ source: CGImageSource) -> ShotInfo {
        ShotInfo(properties: CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:])
    }

    static let canonPresets: [Int: String] = [0: "Auto", 1: "Daylight", 2: "Cloudy", 3: "Tungsten", 4: "Fluorescent",
                                              5: "Flash", 6: "Custom", 8: "Shade", 9: "Kelvin"]

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let n as NSNumber: return n.doubleValue
        case let d as Double: return d
        case let s as String: return Double(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    // 0.004 -> 1/250, 0.3 -> 1/3, 0.5 -> 1/2, 0.4 -> 0.4", 0.6 -> 0.6",
    // 0.8 -> 0.8", 2 -> 2", 1.3 -> 1.3". Below 0.4 s, or when 1/t is a whole
    // number, cameras show a fraction; longer times are shown in seconds.
    static func formatShutter(_ t: Double) -> String? {
        guard t > 0, t.isFinite else { return nil }
        let inverse = 1 / t
        if t < 0.4 || abs(inverse - inverse.rounded()) < 0.02 && inverse >= 2 { return "1/\(Int(inverse.rounded()))" }
        let rounded = (t * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded))\"" : String(format: "%.1f\"", rounded)
    }

    // 2.0 -> f/2, 2.8 -> f/2.8, 1.78 -> f/1.8, 14 -> f/14.
    static func formatAperture(_ f: Double) -> String? {
        guard f > 0, f.isFinite else { return nil }
        let rounded = (f * 10).rounded() / 10
        return rounded == rounded.rounded() ? "f/\(Int(rounded))" : String(format: "f/%.1f", rounded)
    }

    // "AUTO1       " -> "Auto 1", "SUNNY" -> "Sunny", "AUTO" -> "Auto".
    static func formatNikonMode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var out = ""
        var previous: Character?
        for ch in text {
            if let p = previous, p.isLetter, ch.isNumber { out.append(" ") }
            out.append(ch)
            previous = ch
        }
        return out.capitalized
    }
}

// Compact RGB histogram of the displayed image: 64 bins per channel, computed
// from a copy downscaled to at most 256 px, scaled so the tallest bin away
// from the clipped ends fills the height (clipping spikes are capped at 1).
struct Histogram: Equatable, Sendable {
    static let bins = 64
    var red: [Float]
    var green: [Float]
    var blue: [Float]

    init(red: [Float], green: [Float], blue: [Float]) { self.red = red; self.green = green; self.blue = blue }

    init?(image: CGImage, maxSide: Int = 256) {
        let scale = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        self.init(rgbx: pixels)
    }

    // Raw counting step, separated for tests: RGBX bytes, 4 per pixel.
    init(rgbx pixels: [UInt8]) {
        var r = [Float](repeating: 0, count: Self.bins), g = r, b = r
        let shift = 8 - Int(log2(Double(Self.bins)))
        var i = 0
        while i + 3 < pixels.count {
            r[Int(pixels[i] >> shift)] += 1
            g[Int(pixels[i + 1] >> shift)] += 1
            b[Int(pixels[i + 2] >> shift)] += 1
            i += 4
        }
        let inner = (1..<(Self.bins - 1))
        let peak = max(1, inner.map { max(r[$0], g[$0], b[$0]) }.max() ?? 1)
        func norm(_ a: [Float]) -> [Float] { a.map { min(1, $0 / peak) } }
        red = norm(r); green = norm(g); blue = norm(b)
    }
}
