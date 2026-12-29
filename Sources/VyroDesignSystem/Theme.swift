import SwiftUI

public enum VyroTheme {
    /// Vibrant macOS blue used across sidebar icons, active states, buttons, and progress bars.
    public static let accent = Color(red: 0.10, green: 0.52, blue: 1.0)
    public static let accentSoft = Color(red: 0.28, green: 0.64, blue: 1.0)

    /// Deep dark canvas matching modern macOS media hubs.
    public static let canvas = Color(red: 0.08, green: 0.08, blue: 0.09)
    public static let sidebarBase = Color(red: 0.11, green: 0.11, blue: 0.12)
    public static let surfaceElevated = Color(red: 0.15, green: 0.15, blue: 0.165)
    public static let surfaceHover = Color(red: 0.20, green: 0.20, blue: 0.22)
    public static let borderSubtle = Color.white.opacity(0.10)
    public static let textPrimary = Color.white
    public static let textSecondary = Color.white.opacity(0.65)
    public static let textTertiary = Color.white.opacity(0.42)

    /// Vibrant gradient tile palettes for Favourites cards.
    public static let libraryGradient = LinearGradient(
        colors: [Color(red: 1.0, green: 0.48, blue: 0.0), Color(red: 0.98, green: 0.36, blue: 0.02)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    public static let filmsGradient = LinearGradient(
        colors: [Color(red: 0.12, green: 0.62, blue: 1.0), Color(red: 0.08, green: 0.42, blue: 0.98)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    public static let tvShowsGradient = LinearGradient(
        colors: [Color(red: 1.0, green: 0.18, blue: 0.48), Color(red: 0.86, green: 0.12, blue: 0.84)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    public static let animeGradient = LinearGradient(
        colors: [Color(red: 0.50, green: 0.32, blue: 1.0), Color(red: 0.26, green: 0.18, blue: 0.88)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    public static let otherGradient = LinearGradient(
        colors: [Color(red: 0.36, green: 0.86, blue: 0.08), Color(red: 0.18, green: 0.66, blue: 0.06)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )

    public static let standardSpring = Animation.spring(response: 0.34, dampingFraction: 0.84)
    public static let snappySpring = Animation.spring(response: 0.24, dampingFraction: 0.86)
    public static let gentleFade = Animation.easeInOut(duration: 0.22)
}
