import SwiftUI

/// Warm, calm editorial color tokens inspired by Claude for iOS.
enum ClaudeTheme {
    /// Warm alabaster (light) / warm charcoal (dark) main canvas.
    static func canvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.098, green: 0.098, blue: 0.094) // #191918
            : Color(red: 0.980, green: 0.976, blue: 0.961) // #FAF9F5
    }

    /// Elevated surface for floating composer and cards.
    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.137, green: 0.133, blue: 0.125) // #232220
            : Color.white
    }

    /// Clean slide-out sidebar background.
    static func sidebar(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.078, green: 0.078, blue: 0.075) // #141413
            : Color(red: 0.953, green: 0.945, blue: 0.918) // #F3F1EA
    }

    /// Soft user prompt bubble background.
    static func userBubble(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.173, green: 0.169, blue: 0.157) // #2C2B28
            : Color(red: 0.937, green: 0.925, blue: 0.894) // #EFECE4
    }

    /// Subtle hairline border.
    static func hairline(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.09)
            : Color.black.opacity(0.08)
    }

    /// Signature warm terracotta accent.
    static let accent = Color(red: 0.851, green: 0.467, blue: 0.341) // #D97757

    /// Editorial serif or system sans font for assistant responses.
    static func responseFont(serif: Bool) -> Font {
        .system(.body, design: serif ? .serif : .default)
    }

    static var timeGreeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }
}
