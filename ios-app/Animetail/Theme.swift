import SwiftUI

enum Theme {
    /// Brand indigo carried over from the Android app (#818CF8).
    static let brand = Color(red: 0.506, green: 0.549, blue: 0.973)
}

/// App theme override surfaced in Settings.
///
/// Raw-value `String` so it can live in `@AppStorage` directly.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// `nil` lets SwiftUI follow the device's light/dark setting.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}