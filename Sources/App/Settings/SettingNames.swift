import PortVaultCore

extension AppSettings.Language {
    /// Shown in the picker, in the language's own words.
    var name: String {
        switch self {
        case .system: return Localized.text("跟随系统")
        case .english: return "English"
        case .chinese: return Localized.text("简体中文")
        }
    }
}

extension AppSettings.Appearance {
    var name: String {
        switch self {
        case .system: return Localized.text("跟随系统")
        case .light: return Localized.text("浅色")
        case .dark: return Localized.text("深色")
        }
    }
}
