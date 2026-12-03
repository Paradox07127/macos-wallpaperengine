import Foundation
@testable import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("App language runtime probe")
struct AppLanguageRuntimeProbeTests {
    @Test("New languages resolve the selected bundle and locale-aware plurals", arguments: [
        (AppLanguagePreference.german, "Alles bereit", "1 Hintergrundbild", "2 Hintergrundbilder"),
        (.french, "Tout est prêt", "1 fond d’écran", "2 fonds d’écran"),
        (.korean, "준비 완료", "배경화면 1개", "배경화면 2개"),
        (.brazilianPortuguese, "Tudo pronto", "1 papel de parede", "2 papéis de parede"),
    ])
    func newLanguageRoutingAndPlurals(
        language: AppLanguagePreference, ready: String, one: String, other: String
    ) {
        AppLanguageOverride.with(language) {
            #expect(String(localized: "All set", bundle: .appLanguage) == ready)
            let locale = language.locale
            let zero = ["de": "0 Hintergrundbilder", "fr": "0 fond d’écran",
                        "ko": "배경화면 0개", "pt-BR": "0 papel de parede"]
            #expect(String(localized: "\(0) wallpapers", bundle: .appLanguage, locale: locale) == zero[language.rawValue])
            #expect(String(localized: "\(1) wallpapers", bundle: .appLanguage, locale: locale) == one)
            #expect(String(localized: "\(2) wallpapers", bundle: .appLanguage, locale: locale) == other)
        }
    }

    @Test("Korean explicitly reorders the copied and total arguments")
    func koreanArgumentOrder() {
        let format = String(localized: "Copied to %lld / %lld displays", bundle: AppLanguagePreference.korean.localizationBundle())
        #expect(String(format: format, Int64(2), Int64(7)) == "디스플레이 7대 중 2대에 복사됨")
    }

    @MainActor
    @Test("Text picks the plural variant by its \\.locale environment")
    func textPluralVariantFollowsEnvironmentLocale() {
        func wallpapers(_ count: Int, _ locale: String) -> String {
            var environment = EnvironmentValues()
            environment.locale = Locale(identifier: locale)
            return Text("\(count) wallpapers")._resolveText(in: environment)
        }
        #expect(wallpapers(1, "en") == "1 wallpaper")
        #expect(wallpapers(2, "en") == "2 wallpapers")
        #expect(wallpapers(3094, "en") == "3,094 wallpapers")
        #expect(wallpapers(1, "es") == "1 fondo de pantalla")
        #expect(wallpapers(2, "es") == "2 fondos de pantalla")
        #expect(wallpapers(1, "zh-Hans") == "1 个壁纸")
    }
}
