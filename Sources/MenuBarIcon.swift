import AppKit

enum MenuHeader {
    static func title(version: String?) -> String {
        let value = version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = value.isEmpty ? "Quick Loop" : "Quick Loop \(value)"
        return name + " · by Morphine"
    }
}

enum MenuBarIcon: String, CaseIterable {
    case loop, infinity
    static let key = "menuBarIconStyle"

    static func selected(in defaults: UserDefaults) -> Self {
        Self(rawValue: defaults.string(forKey: key) ?? "") ?? .loop
    }

    func select(in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.key)
    }

    var title: String { self == .loop ? "Loop" : "Infinity" }

    // Draw at the display's native scale, with space above and below the lobes.
    static func drawInfinity(in context: CGContext) {
        context.setStrokeColor(gray: 0, alpha: 1)
        context.setLineWidth(1.65)
        context.move(to: CGPoint(x: 9, y: 9))
        context.addCurve(to: CGPoint(x: 17, y: 9), control1: CGPoint(x: 12, y: 5.1), control2: CGPoint(x: 17, y: 3.5))
        context.addCurve(to: CGPoint(x: 9, y: 9), control1: CGPoint(x: 17, y: 14.5), control2: CGPoint(x: 12, y: 12.9))
        context.addCurve(to: CGPoint(x: 1, y: 9), control1: CGPoint(x: 6, y: 5.1), control2: CGPoint(x: 1, y: 3.5))
        context.addCurve(to: CGPoint(x: 9, y: 9), control1: CGPoint(x: 1, y: 14.5), control2: CGPoint(x: 6, y: 12.9))
        context.closePath()
        context.strokePath()
    }

    func image(resources: URL? = Bundle.main.resourceURL) -> NSImage {
        let size = NSSize(width: 33, height: 18)
        let word = NSImage(size: size)
        if self == .loop, let resources {
            for name in ["MenuBarIcon-16.png", "MenuBarIcon-32.png"] {
                if let data = try? Data(contentsOf: resources.appendingPathComponent(name)),
                   let rep = NSBitmapImageRep(data: data) {
                    rep.size = size
                    word.addRepresentation(rep)
                }
            }
        }
        let result = word.representations.isEmpty
            ? NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.saveGState()
                Self.drawInfinity(in: context)
                context.restoreGState()
                return true
            } : word
        result.isTemplate = true
        result.accessibilityDescription = "Quick Loop"
        return result
    }
}
