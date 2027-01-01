import AppKit

enum AppLanguage: Int, CaseIterable {
  case system
  case simplifiedChinese
  case english

  var title: String {
    switch self {
    case .system: String(localized: "Follow System")
    case .simplifiedChinese: "简体中文"
    case .english: "English"
    }
  }

  var identifier: String? {
    switch self {
    case .system: nil
    case .simplifiedChinese: "zh-Hans"
    case .english: "en"
    }
  }
}

@MainActor
struct LanguagePreference {
  let defaults: UserDefaults
  let domain: String

  static var current: Self {
    Self(defaults: .standard, domain: Bundle.main.bundleIdentifier ?? "dev.kern.Kern")
  }

  // The merged defaults include the system's languages even when Kern has no override.
  var selection: AppLanguage {
    get {
      let languages = defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String]

      guard let first = languages?.first else { return .system }

      let language = Locale.Language(identifier: first)

      switch language.languageCode?.identifier {
      case "en": return .english
      case "zh" where language.script?.identifier == "Hans": return .simplifiedChinese
      default: return .system
      }
    }
    nonmutating set {
      if let identifier = newValue.identifier {
        defaults.set([identifier], forKey: "AppleLanguages")
      } else {
        defaults.removeObject(forKey: "AppleLanguages")
      }
    }
  }

  var needsRelaunch: Bool {
    let languages = selection.identifier.map { [$0] }
      ?? (defaults.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String] ?? [])

    let preferred = Bundle.preferredLocalizations(from: ["en", "zh-Hans"], forPreferences: languages)

    return preferred.first != Bundle.main.preferredLocalizations.first
  }
}
