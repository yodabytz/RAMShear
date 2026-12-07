import AppKit

// Keep the supplied artwork intact. Template rendering uses the PNG's alpha
// channel so the menu bar automatically follows the system appearance.
enum Branding {
    static let appIcon = load("app-icon")
    private static let statusArtwork: NSImage = {
        let image = load("statusbar-icon")
        image.isTemplate = true
        return image
    }()

    static func menuBarIcon() -> NSImage {
        let image = statusArtwork.copy() as! NSImage
        image.size = NSSize(width: 27, height: 18)
        return image
    }

    private static func load(_ name: String) -> NSImage {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png")
                ?? Bundle.module.url(forResource: name, withExtension: "png"),
              let image = NSImage(contentsOf: url) else {
            preconditionFailure("Missing bundled RAMShear artwork: \(name)")
        }
        return image
    }
}
