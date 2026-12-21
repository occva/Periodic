import AppKit
import Combine

/// The application keeps observing calendar changes even when no scene is visible.
@MainActor
final class ApplicationDateMonitor {
    private let events: AnyCancellable

    init(
        center: NotificationCenter = .default,
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        onChange: @escaping @MainActor () -> Void
    ) {
        let dates = [
            Notification.Name.NSCalendarDayChanged,
            .NSSystemClockDidChange,
            .NSSystemTimeZoneDidChange,
            NSApplication.didBecomeActiveNotification
        ].map { center.publisher(for: $0) }
        let wake = workspaceCenter.publisher(for: NSWorkspace.didWakeNotification)
        events = Publishers.MergeMany(dates + [wake])
            .receive(on: DispatchQueue.main)
            .sink { _ in onChange() }
    }
}
