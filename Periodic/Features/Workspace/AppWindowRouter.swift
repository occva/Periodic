import AppKit
import Observation

enum MainWindowRoute: Equatable, Sendable {
    case dashboard(dueHorizon: DueHorizon?)
    case overview
    case subscriptionDetails(UUID)
    case newSubscription
    case templateLibrary

    var destination: AppDestination {
        switch self {
        case .dashboard, .newSubscription: .dashboard
        case .overview, .subscriptionDetails: .overview
        case .templateLibrary: .templates
        }
    }

    var dueHorizon: DueHorizon? {
        switch self {
        case .dashboard(let dueHorizon): dueHorizon
        case .overview, .subscriptionDetails, .newSubscription, .templateLibrary: nil
        }
    }
}

@MainActor
@Observable
final class AppWindowRouter {
    private final class WeakWindow {
        weak var value: NSWindow?

        init(_ value: NSWindow) {
            self.value = value
        }
    }

    private var windows: [UUID: WeakWindow] = [:]
    private var routes: [UUID: MainWindowRoute] = [:]
    private(set) var pendingNewWindowRoute: MainWindowRoute?
    private static let registrationTimeout: Duration = .seconds(3)
    private var registrationDeadline: ContinuousClock.Instant?
    private var isMenuBarAvailable = true
    private(set) var routeRevision = 0
    @ObservationIgnored var onFirstMainWindowOpened: (@MainActor () -> Void)?
    @ObservationIgnored var onAllMainWindowsClosed: (@MainActor () -> Void)?

    func register(window: NSWindow, id: UUID) {
        discardClosedWindows()
        if windows.isEmpty {
            setActivationPolicy(.regular)
            onFirstMainWindowOpened?()
        }
        windows[id] = WeakWindow(window)
        registrationDeadline = nil
        if let pendingNewWindowRoute {
            routes[id] = pendingNewWindowRoute
            self.pendingNewWindowRoute = nil
            routeRevision &+= 1
        }
    }

    func unregister(window: NSWindow, id: UUID) {
        guard windows[id]?.value === window else { return }
        windows[id] = nil
        routes[id] = nil
    }

    func setMenuBarAvailable(_ isAvailable: Bool) {
        guard isMenuBarAvailable != isAvailable else { return }
        isMenuBarAvailable = isAvailable
        discardClosedWindows()
        setActivationPolicy(isAvailable && windows.isEmpty ? .accessory : .regular)
    }

    func mainWindowDidClose() {
        discardClosedWindows()
        guard windows.isEmpty else { return }
        onAllMainWindowsClosed?()
        if isMenuBarAvailable {
            setActivationPolicy(.accessory)
        }
    }

    func open(
        _ route: MainWindowRoute,
        now: ContinuousClock.Instant = .now,
        createWindow: () -> Void
    ) {
        discardClosedWindows()
        if let target = preferredWindow() {
            routes[target.id] = route
            routeRevision &+= 1
            activate(target.window)
            return
        }
        // openWindow has no failure callback. Coalesce fast clicks but let a later
        // user action retry if SwiftUI never registered the requested window.
        pendingNewWindowRoute = route
        if let registrationDeadline, now < registrationDeadline { return }
        registrationDeadline = now.advanced(by: Self.registrationTimeout)
        activateApplication()
        createWindow()
    }

    func consumeRoute(for windowID: UUID) -> MainWindowRoute? {
        routes.removeValue(forKey: windowID)
    }

    private func activateApplication() {
        setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func terminateApplication() {
        NSApp.terminate(nil)
    }

    private func preferredWindow() -> (id: UUID, window: NSWindow)? {
        for orderedWindow in NSApp.orderedWindows {
            if let match = windows.first(where: { $0.value.value === orderedWindow }),
               !orderedWindow.isMiniaturized {
                return (match.key, orderedWindow)
            }
        }
        guard let match = windows.first(where: { $0.value.value != nil }),
              let window = match.value.value else {
            return nil
        }
        return (match.key, window)
    }

    private func discardClosedWindows() {
        let closedIDs = windows.compactMap { id, window in
            window.value == nil ? id : nil
        }
        for id in closedIDs {
            windows[id] = nil
            routes[id] = nil
        }
    }

    private func activate(_ window: NSWindow) {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        activateApplication()
    }

    private func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        guard NSApp.activationPolicy() != policy else { return }
        guard NSApp.setActivationPolicy(policy) else {
            AppLog.lifecycle.error("Unable to change application activation policy")
            return
        }
    }
}
