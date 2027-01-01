import AppKit
import Testing

@testable import KernUI

@MainActor
struct AppLanguageTests {
  @Test func generalPaneSavesOnlyTheAppLanguageAndCanReturnToTheSystemLanguage() {
    let suite = TestDefaults()
    let language = LanguagePreference(defaults: suite.defaults, domain: suite.suiteName)
    let preferences = PreferencesStore(defaults: suite.defaults)
    let general = GeneralSettings(preferences: preferences, loginItem: LoginItemManager(), language: language)
    let control = general.languageControl

    #expect(control.itemTitles == ["Follow System", "简体中文", "English"])
    #expect(control.indexOfSelectedItem == 0)

    for choice in [AppLanguage.simplifiedChinese, .english, .system] {
      control.selectItem(at: choice.rawValue)
      control.sendAction(control.action, to: control.target)

      let saved = suite.defaults.persistentDomain(forName: suite.suiteName)?["AppleLanguages"] as? [String]

      #expect(saved == choice.identifier.map { [$0] })
      #expect(language.selection == choice)
      #expect(preferences.preferences == .standard)

      if choice != .system {
        let current = Bundle.main.preferredLocalizations.first ?? "en"

        #expect(general.relaunchButton.isHidden == (choice.identifier == current))
      }
    }
  }

  @Test func readsRegionalLanguageOverridesFromSystemSettings() {
    let suite = TestDefaults()
    let language = LanguagePreference(defaults: suite.defaults, domain: suite.suiteName)

    suite.defaults.set(["zh-Hans-CN"], forKey: "AppleLanguages")
    #expect(language.selection == .simplifiedChinese)

    suite.defaults.set(["en-GB"], forKey: "AppleLanguages")
    #expect(language.selection == .english)
  }
}
