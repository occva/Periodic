import AppKit
import SwiftUI

struct MenuBarStatusLabel: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PreferenceKey.exchangeRateBaseCurrency) private var baseCurrency = CurrencyCode.cny
    @AppStorage(PreferenceKey.menuBarShowsForecasts) private var showsForecasts = true

    let feature: MenuBarFeature
    let services: AppServices

    var body: some View {
        statusLabel
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(feature.statusItemAccessibilityLabel)
            .help(feature.statusItemAccessibilityLabel)
            .task {
                await feature.reload(
                    using: services,
                    targetCurrency: baseCurrency,
                    shouldLoadExchangeRates: showsForecasts
                )
            }
            .onChange(of: services.subscriptionDataVersion) { _, _ in
                reload()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    reload()
                }
            }
            .onChange(of: baseCurrency) { _, _ in
                reload()
            }
            .onChange(of: showsForecasts) { _, _ in
                reload()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                reload()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in
                reload()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                reload()
            }
    }

    @ViewBuilder
    private var statusLabel: some View {
        if let dueCountText {
            Label {
                Text(dueCountText)
            } icon: {
                Image(nsImage: MenuBarLogo.image)
                    .renderingMode(.original)
            }
            .labelStyle(.titleAndIcon)
        } else {
            Image(nsImage: MenuBarLogo.image)
                .renderingMode(.original)
        }
    }

    private var dueCountText: String? {
        guard let count = feature.snapshot?.dueTodayCount, count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    private func reload() {
        Task { @MainActor in
            await feature.reload(
                using: services,
                targetCurrency: baseCurrency,
                shouldLoadExchangeRates: showsForecasts
            )
        }
    }
}

@MainActor
private enum MenuBarLogo {
    static let image: NSImage = {
        guard let image = NSApplication.shared.applicationIconImage.copy() as? NSImage else {
            return NSImage(size: NSSize(width: 18, height: 18))
        }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = false
        return image
    }()
}
