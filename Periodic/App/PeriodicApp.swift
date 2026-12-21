import SwiftUI

@main
struct PeriodicApp: App {
    @Environment(\.openWindow) private var openWindow
    @State private var services: AppServices
    @State private var updates: AppUpdateService
    @State private var menuBarFeature = MenuBarFeature()
    @State private var windowRouter: AppWindowRouter
    @State private var memoryPressureMonitor: ApplicationMemoryPressureMonitor
    @State private var dateMonitor: ApplicationDateMonitor
    @AppStorage(PreferenceKey.menuBarEnabled) private var menuBarEnabled = true

    init() {
        let services = AppServices()
        let windowRouter = AppWindowRouter()
        windowRouter.onFirstMainWindowOpened = ServiceIconImageCaches.restoreLimits
        windowRouter.onAllMainWindowsClosed = { [weak services] in
            services?.releaseForegroundCaches()
            ServiceIconImageCaches.shrinkAll()
        }
        _services = State(initialValue: services)
        _updates = State(initialValue: AppUpdateService(
            terminationGuard: services.terminationGuard
        ))
        _windowRouter = State(initialValue: windowRouter)
        _memoryPressureMonitor = State(initialValue: ApplicationMemoryPressureMonitor { [weak services] in
            services?.handleMemoryPressure()
            ServiceIconImageCaches.removeAll()
        })
        _dateMonitor = State(initialValue: ApplicationDateMonitor { [weak services] in
            services?.dateContextDidChange()
        })
        Task { @MainActor [services] in
            do {
                try await services.prepareApplicationDataIfNeeded()
            } catch {
                AppLog.lifecycle.error("Failed to prepare subscription data at launch")
            }
            // A failed asset migration can still leave a complete, readable reminder set.
            services.enqueueSubscriptionNotificationReconciliation()
            services.mcpServer.startMonitoring()
            await services.mcpServer.startIfEnabled()
        }
    }

    var body: some Scene {
        WindowGroup(AppConfiguration.displayName, id: AppConfiguration.mainWindowID) {
            ContentView(services: services, windowRouter: windowRouter)
                .environment(services)
                .environment(windowRouter)
                .environment(\.appleIconCache, services.appleIconCache)
                .modifier(AppearanceModifier())
                .modifier(LocalizationModifier())
                .modifier(CurrencyDisplayModifier())
        }
        .onChange(of: menuBarEnabled, initial: true) { _, enabled in
            windowRouter.setMenuBarAvailable(enabled)
        }
        .onChange(of: services.subscriptionNotifications.selection.subscriptionID, initial: true) {
            guard let id = services.subscriptionNotifications.selection.consume() else { return }
            windowRouter.open(.subscriptionDetails(id)) {
                openWindow(id: AppConfiguration.mainWindowID)
            }
        }
        .defaultSize(width: 1200, height: 880)
        .windowResizability(.contentMinSize)
        .commands {
            AppCommands(updates: updates)
            SidebarCommands()
        }

        MenuBarExtra(isInserted: $menuBarEnabled) {
            MenuBarSubscriptionView(
                feature: menuBarFeature,
                services: services,
                windowRouter: windowRouter
            )
            .environment(\.appleIconCache, services.appleIconCache)
            .modifier(AppearanceModifier())
            .modifier(LocalizationModifier())
            .modifier(CurrencyDisplayModifier())
        } label: {
            MenuBarStatusLabel(feature: menuBarFeature, services: services)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(services)
                .environment(updates)
                .environment(\.appleIconCache, services.appleIconCache)
                .modifier(AppearanceModifier())
                .modifier(LocalizationModifier())
                .modifier(CurrencyDisplayModifier())
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
    }
}
