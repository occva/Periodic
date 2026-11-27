import SwiftUI

struct SidebarView: View {
    @Binding var selection: AppDestination?
    @AppStorage(PreferenceKey.language) private var language = AppLanguage.system

    var body: some View {
        List(AppDestination.allCases, selection: $selection) { destination in
            Label(AppLocalization.string(destination.titleKey), systemImage: destination.symbolName)
                .tag(destination)
                .accessibilityIdentifier("destination-\(destination.rawValue)")
        }
        .id(language)
        .listStyle(.sidebar)
        .navigationTitle(AppConfiguration.displayName)
    }
}
