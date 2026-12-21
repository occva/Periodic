import AppKit
import Testing
@testable import Periodic

@MainActor
struct AppWindowRouterTests {
    @Test func newWindowRequestIsDeliveredOnceAfterRegistration() {
        let router = AppWindowRouter()
        let window = makeWindow()
        let windowID = UUID()
        let route = MainWindowRoute.subscriptionDetails(UUID())

        router.open(route) { router.register(window: window, id: windowID) }
        #expect(router.pendingNewWindowRoute == nil)
        #expect(router.consumeRoute(for: windowID) == route)
        #expect(router.consumeRoute(for: windowID) == nil)
    }

    @Test func successiveRequestsWhileOpeningUseOneWindowAndLatestSelection() {
        let router = AppWindowRouter()
        let selection = SubscriptionNotificationSelection()
        let target = UUID()
        var openings = 0
        router.open(.overview) { openings += 1 }
        selection.select(target)
        if let id = selection.consume() {
            router.open(.subscriptionDetails(id)) { openings += 1 }
        }
        let window = makeWindow()
        let windowID = UUID()
        router.register(window: window, id: windowID)
        #expect(openings == 1)
        #expect(router.consumeRoute(for: windowID) == .subscriptionDetails(target))
        #expect(selection.consume() == nil)
    }

    @Test func stalledCreationAllowsAnotherClickToOpenTheLatestRoute() {
        let router = AppWindowRouter()
        let start = ContinuousClock.now
        let id = UUID()
        let window = makeWindow()
        let target = MainWindowRoute.subscriptionDetails(UUID())
        var attempts = 0
        router.open(.overview, now: start) { attempts += 1 }
        router.open(.newSubscription, now: start.advanced(by: .milliseconds(100))) { attempts += 1 }
        #expect(attempts == 1)
        router.open(target, now: start.advanced(by: .seconds(3))) {
            attempts += 1
            router.register(window: window, id: id)
        }
        #expect(attempts == 2)
        #expect(router.consumeRoute(for: id) == target)
        #expect(router.consumeRoute(for: id) == nil)
        router.unregister(window: window, id: id)
        router.mainWindowDidClose()
        router.open(.overview, now: start.advanced(by: .seconds(3))) { attempts += 1 }
        #expect(attempts == 3)
    }

    @Test func closingLastWindowNotifiesLifecycleCallback() {
        let router = AppWindowRouter()
        let first = makeWindow()
        let second = makeWindow()
        let firstID = UUID()
        let secondID = UUID()
        var foregroundEntries = 0
        router.onFirstMainWindowOpened = { foregroundEntries += 1 }
        router.register(window: first, id: firstID)
        router.register(window: second, id: secondID)
        #expect(foregroundEntries == 1)
        var didReleaseForegroundCaches = false
        router.onAllMainWindowsClosed = { didReleaseForegroundCaches = true }

        router.unregister(window: first, id: firstID)
        router.mainWindowDidClose()
        #expect(!didReleaseForegroundCaches)

        router.unregister(window: second, id: secondID)
        router.mainWindowDidClose()
        #expect(didReleaseForegroundCaches)
        router.setMenuBarAvailable(false)
        #expect(NSApp.activationPolicy() == .regular)
        router.register(window: first, id: firstID)
        #expect(foregroundEntries == 2)
    }

    @Test func routeMapsToInitialDestinationAndDueHorizon() {
        #expect(MainWindowRoute.dashboard(dueHorizon: nil).destination == .dashboard)
        #expect(MainWindowRoute.dashboard(dueHorizon: .sevenDays).dueHorizon == .sevenDays)
        #expect(MainWindowRoute.overview.destination == .overview)
        #expect(MainWindowRoute.subscriptionDetails(UUID()).destination == .overview)
        #expect(MainWindowRoute.newSubscription.destination == .dashboard)
        #expect(MainWindowRoute.templateLibrary.destination == .templates)
        #expect(MainWindowRoute.overview.dueHorizon == nil)
    }

    private func makeWindow() -> NSWindow {
        NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
    }
}
