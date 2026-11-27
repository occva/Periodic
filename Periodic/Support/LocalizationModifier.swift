import SwiftUI

struct LocalizationModifier: ViewModifier {
    @AppStorage(PreferenceKey.language) private var language = AppLanguage.system

    func body(content: Content) -> some View {
        content
            .environment(\.locale, language.locale)
            .onAppear { AppServicesMenuLocalizer.apply(language: language) }
            .onChange(of: language) { _, language in
                AppServicesMenuLocalizer.apply(language: language)
            }
    }
}
