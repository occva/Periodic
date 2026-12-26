import SwiftUI

struct SidebarView: View {
    @Binding var selection: AppDestination?
    @AppStorage(PreferenceKey.language) private var language = AppLanguage.system
    @Environment(\.appearsActive) private var appearsActive
    @State private var hints = SidebarShortcutHints.hidden

    var body: some View {
        List(AppDestination.allCases, selection: $selection) { destination in
            HStack {
                Label(destination.title, systemImage: destination.symbolName)
                if hints == .visible,
                   let shortcut = SidebarShortcut.all.first(where: { $0.destination == destination }) {
                    Spacer(minLength: 4)
                    Text(verbatim: "⌘\(shortcut.key)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
            }
            .tag(destination)
            .accessibilityIdentifier("destination-\(destination.rawValue)")
        }
        .id(language)
        .listStyle(.sidebar)
        .navigationTitle(AppConfiguration.displayName)
        .onModifierKeysChanged(mask: [.command, .shift, .option, .control]) { _, modifiers in
            hints.update(modifiers: appearsActive ? modifiers : [])
        }
        .onChange(of: appearsActive) { _, active in
            if !active { hints = .hidden }
        }
        .onDisappear { hints = .hidden }
        .task(id: hints) {
            guard case .waiting(let deadline) = hints else { return }
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            hints.revealIfDue()
        }
    }
}
