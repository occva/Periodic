import AppKit
import SwiftUI

struct WindowRegistrationView: NSViewRepresentable {
    @AppStorage(PreferenceKey.menuBarEnabled) private var isMenuBarAvailable = true

    let windowID: UUID
    let router: AppWindowRouter

    func makeNSView(context: Context) -> RegistrationView {
        RegistrationView(windowID: windowID, router: router)
    }

    func updateNSView(_ view: RegistrationView, context: Context) {
        router.setMenuBarAvailable(isMenuBarAvailable)
        view.update(windowID: windowID, router: router)
    }

    static func dismantleNSView(_ view: RegistrationView, coordinator: Void) {
        view.unregisterCurrentWindow()
    }
}

@MainActor
final class RegistrationView: NSView, NSWindowDelegate {
    private var windowID: UUID
    private weak var router: AppWindowRouter?
    private weak var registeredWindow: NSWindow?

    // AppKit invokes delegate forwarding on the main thread, but NSObject's
    // forwarding APIs are imported as nonisolated.
    nonisolated(unsafe) private weak var forwardingDelegate: (any NSWindowDelegate)?

    init(windowID: UUID, router: AppWindowRouter) {
        self.windowID = windowID
        self.router = router
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            unregisterCurrentWindow()
            return
        }
        registerCurrentWindowIfNeeded()
    }

    func update(windowID: UUID, router: AppWindowRouter) {
        if self.windowID != windowID || self.router !== router {
            unregisterCurrentWindow()
            self.windowID = windowID
            self.router = router
        }
        registerCurrentWindowIfNeeded()
    }

    func unregisterCurrentWindow() {
        guard let registeredWindow else { return }
        if registeredWindow.delegate === self {
            registeredWindow.delegate = forwardingDelegate
        }
        forwardingDelegate = nil
        router?.unregister(window: registeredWindow, id: windowID)
        self.registeredWindow = nil
    }

    private func registerCurrentWindowIfNeeded() {
        guard let window else { return }
        guard registeredWindow !== window || window.delegate !== self else { return }
        unregisterCurrentWindow()
        registeredWindow = window
        forwardingDelegate = window.delegate
        window.delegate = self
        router?.register(window: window, id: windowID)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let forwardedDecision = forwardingDelegate?.windowShouldClose?(sender) ?? true
        guard forwardedDecision, let router else { return forwardedDecision }
        return !router.hideToMenuBar(sender)
    }

    override nonisolated func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector)
            || forwardingDelegate?.responds(to: selector) == true
    }

    override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
        guard forwardingDelegate?.responds(to: selector) == true else {
            return super.forwardingTarget(for: selector)
        }
        return forwardingDelegate
    }
}

