import SwiftUI
import Testing
@testable import Periodic

struct SidebarShortcutTests {
    @Test func commandNumbersFollowTheSixSidebarPages() {
        #expect(String(SidebarShortcut.all.map(\.key)) == "123456")
        #expect(SidebarShortcut.all.map(\.destination) == [
            .dashboard, .calendar, .report, .timeline, .overview, .templates
        ])
    }

    @Test func hintsOnlyAppearAfterHoldingCommandAndHideOnRelease() {
        let start = ContinuousClock.now
        var hints = SidebarShortcutHints.hidden
        hints.update(modifiers: .command, at: start)
        hints.revealIfDue(at: start + .milliseconds(399))
        #expect(hints != .visible)
        hints.revealIfDue(at: start + .milliseconds(400))
        #expect(hints == .visible)
        hints.update(modifiers: [])
        #expect(hints == .hidden)
    }

    @Test func shortPressCannotRevealHintsDuringTheNextPress() {
        let start = ContinuousClock.now
        var hints = SidebarShortcutHints.hidden
        hints.update(modifiers: .command, at: start)
        hints.update(modifiers: [], at: start + .milliseconds(100))
        hints.update(modifiers: .command, at: start + .milliseconds(200))
        hints.revealIfDue(at: start + .milliseconds(400))
        #expect(hints != .visible)
        hints.revealIfDue(at: start + .milliseconds(600))
        #expect(hints == .visible)
    }

    @Test func otherModifiersCancelTheHold() {
        let start = ContinuousClock.now
        for modifier in [EventModifiers.shift, .control, .option] {
            var hints = SidebarShortcutHints.hidden
            hints.update(modifiers: .command, at: start)
            hints.update(modifiers: [.command, modifier], at: start + .milliseconds(100))
            hints.revealIfDue(at: start + .seconds(1))
            #expect(hints == .hidden)
        }
    }
}
