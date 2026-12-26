import SwiftUI

enum SidebarShortcutHints: Equatable {
    case hidden
    case waiting(until: ContinuousClock.Instant)
    case visible

    mutating func update(modifiers: EventModifiers, at now: ContinuousClock.Instant = .now) {
        guard modifiers == .command else {
            self = .hidden
            return
        }
        if self == .hidden {
            self = .waiting(until: now + .milliseconds(400))
        }
    }

    mutating func revealIfDue(at now: ContinuousClock.Instant = .now) {
        guard case .waiting(let deadline) = self, now >= deadline else { return }
        self = .visible
    }
}
