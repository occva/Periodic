import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case simplifiedChinese
    case english

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: AppLocalization.string("跟随系统")
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        }
    }

    var locale: Locale {
        switch self {
        case .system: .autoupdatingCurrent
        case .simplifiedChinese: Locale(identifier: "zh-Hans")
        case .english: Locale(identifier: "en")
        }
    }

    fileprivate var localizationCode: String? {
        switch self {
        case .system: nil
        case .simplifiedChinese: "zh-Hans"
        case .english: "en"
        }
    }
}

enum AppLocalization {
    static func string(_ key: String) -> String {
        string(key, table: nil)
    }

    static func string(_ key: String, table: String?) -> String {
        string(key, table: table, language: selectedLanguage(in: .standard))
    }

    static func string(
        _ key: String,
        table: String? = nil,
        language: AppLanguage
    ) -> String {
        bundle(for: language).localizedString(forKey: key, value: key, table: table)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        let language = selectedLanguage(in: .standard)
        return format(key, arguments: arguments, language: language)
    }

    static func format(
        _ key: String,
        arguments: [CVarArg],
        language: AppLanguage
    ) -> String {
        String(
            format: string(key, language: language),
            locale: language.locale,
            arguments: arguments
        )
    }

    static var activeLanguage: AppLanguage { selectedLanguage(in: .standard) }

    static var activeLocale: Locale { selectedLanguage(in: .standard).locale }
    static func yearMonth(_ date: Date, language: AppLanguage? = nil) -> String {
        let language = language ?? selectedLanguage(in: .standard)
        return date.formatted(
            .dateTime.year().month(.wide).locale(language.locale)
        )
    }

    static var activeLanguageIdentifier: String {
        let language = selectedLanguage(in: .standard)
        return language.localizationCode ?? Locale.autoupdatingCurrent.identifier
    }

    private static func selectedLanguage(in defaults: UserDefaults) -> AppLanguage {
        defaults.string(forKey: PreferenceKey.language)
            .flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    private static func bundle(for language: AppLanguage) -> Bundle {
        guard let code = language.localizationCode,
              let path = Bundle.main.path(forResource: code, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            return .main
        }
        return bundle
    }
}

enum AppPreferenceValues {
    static var datasetID: UUID {
        datasetID(in: .standard)
    }

    static func datasetID(in defaults: UserDefaults) -> UUID {
        if let rawValue = defaults.string(forKey: PreferenceKey.datasetID),
           let value = UUID(uuidString: rawValue) {
            return value
        }
        let value = UUID()
        defaults.set(value.uuidString, forKey: PreferenceKey.datasetID)
        return value
    }

    static var defaultCurrency: CurrencyCode { defaultCurrency(in: .standard) }

    static func defaultCurrency(in defaults: UserDefaults) -> CurrencyCode {
        defaults.string(forKey: PreferenceKey.defaultCurrency)
            .flatMap(CurrencyCode.init(rawValue:)) ?? .cny
    }

    static var defaultDestination: AppDestination { defaultDestination(in: .standard) }

    static func defaultDestination(in defaults: UserDefaults) -> AppDestination {
        AppDestination.destination(
            for: defaults.string(forKey: PreferenceKey.defaultDestination)
        )
    }

    static var currencyDisplayStyle: CurrencyDisplayStyle {
        currencyDisplayStyle(in: .standard)
    }

    static func currencyDisplayStyle(in defaults: UserDefaults) -> CurrencyDisplayStyle {
        defaults.bool(forKey: PreferenceKey.usesCurrencySymbols) ? .symbol : .code
    }

    static var exchangeRateBaseCurrency: CurrencyCode {
        let rawValue = UserDefaults.standard.string(forKey: PreferenceKey.exchangeRateBaseCurrency)
        return rawValue.flatMap(CurrencyCode.init(rawValue:)) ?? .cny
    }

    static var defaultTimelineRange: TimelineRange {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: PreferenceKey.defaultTimelineRange) != nil else {
            return TimelinePreferences.defaultRange
        }
        return TimelinePreferences.range(
            for: defaults.integer(forKey: PreferenceKey.defaultTimelineRange)
        )
    }
}
