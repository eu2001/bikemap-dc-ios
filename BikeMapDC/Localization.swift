import Foundation
import SwiftUI

/// Language of the app (Settings → Language). "system" follows the iPhone.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, en, es
    static let key = "appLanguage"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return L("Same as iPhone", "Igual que el iPhone")
        case .en:     return "English"
        case .es:     return "Español"
        }
    }
    static var isSpanish: Bool {
        switch UserDefaults.standard.string(forKey: key) ?? "system" {
        case "es": return true
        case "en": return false
        default:   return Locale.preferredLanguages.first?.hasPrefix("es") ?? false
        }
    }
}

/// Every text of the app, in English and Latin American Spanish.
func L(_ en: @autoclosure () -> String, _ es: @autoclosure () -> String) -> String {
    AppLanguage.isSpanish ? es() : en()
}

extension Locale {
    static var app: Locale { Locale(identifier: AppLanguage.isSpanish ? "es_US" : "en_US") }
}

/// The database counts in km; people in DC read miles.
let milesPerKm = 0.621371

struct LanguagePicker: View {
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system.rawValue
    var body: some View {
        Picker(selection: $language) {
            ForEach(AppLanguage.allCases) { Text($0.label).tag($0.rawValue) }
        } label: { Label(L("Language", "Idioma"), systemImage: "globe") }
    }
}
