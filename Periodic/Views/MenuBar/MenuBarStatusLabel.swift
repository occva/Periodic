import AppKit
import SwiftUI

struct MenuBarStatusLabel: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PreferenceKey.exchangeRateBaseCurrency) private var baseCurrency = CurrencyCode.cny
    @AppStorage(PreferenceKey.menuBarShowsForecasts) private var showsForecasts = true

    let feature: MenuBarFeature
    let services: AppServices

    var body: some View {
        HStack(spacing: 3) {
            Image("MenuBarIcon")
                .renderingMode(.template)
            if let count = feature.snapshot?.dueTodayCount, count > 0 {
                Text(count > 99 ? "99+" : "\(count)")
            }
        }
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
