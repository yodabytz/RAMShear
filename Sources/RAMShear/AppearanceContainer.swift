import SwiftUI

/// Keep SwiftUI's semantic text colors in step with the native window surface.
/// Changing NSApp.appearance alone can leave an existing hosting view using its
/// previous color scheme, particularly when the system and app choices differ.
struct AppearanceContainer<Content: View>: View {
    @ObservedObject var preferences: Preferences
    @Environment(\.colorScheme) private var inheritedScheme
    let content: Content

    private var selectedScheme: ColorScheme? {
        switch preferences.appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some View {
        content
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, selectedScheme ?? inheritedScheme)
    }
}
