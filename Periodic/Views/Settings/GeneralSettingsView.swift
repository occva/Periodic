import AppKit
import SwiftUI

struct GeneralSettingsView: View {
    @Environment(AppServices.self) private var services
    @AppStorage(PreferenceKey.appearance) private var appearance = AppAppearance.system
    @AppStorage(PreferenceKey.defaultDestination) private var defaultDestination =
        AppDestination.defaultDestination.rawValue
    @AppStorage(PreferenceKey.language) private var language = AppLanguage.system
    @AppStorage(PreferenceKey.defaultCurrency) private var defaultCurrency = CurrencyCode.cny
    @AppStorage(PreferenceKey.selectedCurrencies) private var selectedCurrenciesRaw = ""
    @AppStorage(PreferenceKey.usesCurrencySymbols) private var usesCurrencySymbols = false
    @AppStorage(PreferenceKey.menuBarEnabled) private var menuBarEnabled = true
    @AppStorage(PreferenceKey.menuBarDueHorizon) private var menuBarDueHorizon =
        MenuBarPreferences.defaultDueHorizon.rawValue
    @AppStorage(PreferenceKey.menuBarShowsForecasts) private var menuBarShowsForecasts = true
    @AppStorage(PreferenceKey.defaultTimelineRange) private var defaultTimelineRange =
        TimelinePreferences.defaultRange.rawValue
    @State private var isUpdatingNotifications = false
    @State private var error: PresentedError?

    var body: some View {
        Form {
            Section(AppLocalization.string("显示")) {
                Picker(AppLocalization.string("外观"), selection: $appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(AppLocalization.string(option.title)).tag(option)
                    }
                }
                .accessibilityIdentifier("appearance-picker")

                Picker(AppLocalization.string("默认打开页面"), selection: $defaultDestination) {
                    ForEach(AppDestination.allCases) { destination in
                        Label(
                            AppLocalization.string(destination.titleKey),
                            systemImage: destination.symbolName
                        )
                        .tag(destination.rawValue)
                    }
                }

                Picker(AppLocalization.string("默认时间轴范围"), selection: $defaultTimelineRange) {
                    ForEach(TimelineRange.allCases) { range in
                        Text(AppLocalization.string(range.title)).tag(range.rawValue)
                    }
                }
            }

            Section(AppLocalization.string("语言与地区")) {
                Picker(AppLocalization.string("语言"), selection: $language) {
                    ForEach(AppLanguage.allCases) { option in
                        Text(AppLocalization.string(option.title)).tag(option)
                    }
                }

                Picker(AppLocalization.string("默认货币"), selection: $defaultCurrency) {
                    ForEach(CurrencyPreferences.availableCurrencies(
                        from: selectedCurrenciesRaw,
                        including: defaultCurrency
                    )) { currency in
                        Text(currency.rawValue).tag(currency)
                    }
                }

                Toggle(AppLocalization.string("使用货币符号"), isOn: $usesCurrencySymbols)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("currency-symbol-toggle")
            }

            Section(AppLocalization.string("菜单栏")) {
                Toggle(AppLocalization.string("在菜单栏显示 Periodic"), isOn: $menuBarEnabled)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("menu-bar-enabled-toggle")

                Picker(AppLocalization.string("默认临期范围"), selection: $menuBarDueHorizon) {
                    ForEach(DueHorizon.allCases) { horizon in
                        Text(AppLocalization.string(horizon.title)).tag(horizon.rawValue)
                    }
                }
                .disabled(!menuBarEnabled)

                Toggle(AppLocalization.string("显示预估金额"), isOn: $menuBarShowsForecasts)
                    .toggleStyle(.switch)
                    .disabled(!menuBarEnabled)
            }

            Section(AppLocalization.string("系统通知")) {
                LabeledContent(AppLocalization.string("权限与状态")) {
                    Label(notificationStatusTitle, systemImage: notificationStatusSymbol)
                        .foregroundStyle(notificationStatusColor)
                }

                Text(notificationStatusDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    if services.subscriptionNotifications.status == .authorizationRequired {
                        Button(AppLocalization.string("允许通知")) { requestNotificationAuthorization() }
                            .disabled(isUpdatingNotifications)
                    }
                    Button(AppLocalization.string("重新安排")) { reconcileNotifications() }
                        .disabled(isUpdatingNotifications)
                    Button(AppLocalization.string("打开系统通知设置")) { openSystemNotificationSettings() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            menuBarDueHorizon = MenuBarPreferences.normalizedDueHorizonRawValue(menuBarDueHorizon)
            defaultTimelineRange = TimelinePreferences.normalizedRangeRawValue(
                defaultTimelineRange
            )
            defaultDestination = AppDestination.normalizedRawValue(defaultDestination)
        }
        .onChange(of: language) {
            reconcileNotifications()
        }
        .errorAlert($error)
    }

    private var notificationStatusTitle: String {
        switch services.subscriptionNotifications.status {
        case .idle: AppLocalization.string("尚未检查")
        case .authorizationRequired: AppLocalization.string("尚未请求权限")
        case let .ready(scheduledCount, deferredCount, failedCount):
            if deferredCount > 0 || failedCount > 0 {
                AppLocalization.string("部分待重试")
            } else {
                AppLocalization.string(scheduledCount > 0 ? "已安排" : "已送达或无需重排")
            }
        case .noReminders: AppLocalization.string("暂无提醒")
        case .denied: AppLocalization.string("通知已关闭")
        case .failed: AppLocalization.string("安排失败")
        }
    }

    private var notificationStatusSymbol: String {
        switch services.subscriptionNotifications.status {
        case .idle, .authorizationRequired, .noReminders: "bell"
        case .ready: "bell.badge"
        case .denied: "bell.slash"
        case .failed: "exclamationmark.triangle"
        }
    }

    private var notificationStatusColor: Color {
        switch services.subscriptionNotifications.status {
        case .authorizationRequired, .denied, .failed: .orange
        default: .secondary
        }
    }

    private var notificationStatusDetail: String {
        switch services.subscriptionNotifications.status {
        case .idle:
            return AppLocalization.string("打开主窗口后会检查订阅提醒。")
        case .authorizationRequired:
            return AppLocalization.string("订阅提醒已保存；允许系统通知后才会安排发送。")
        case let .ready(scheduledCount, deferredCount, failedCount):
            if deferredCount > 0 || failedCount > 0 {
                return AppLocalization.format(
                    "已安排 %d 项，%d 项延后，%d 项失败。",
                    scheduledCount,
                    deferredCount,
                    failedCount
                )
            } else if scheduledCount > 0 {
                return AppLocalization.format("已安排 %d 项到期提醒。", scheduledCount)
            } else {
                return AppLocalization.string("今日提醒已处理；订阅日期或提醒设置变化后会自动重新核对。")
            }
        case .noReminders:
            return AppLocalization.string("启用“到期提醒”或“服务商自动续费”后，会在到期日发送提醒。")
        case .denied:
            return AppLocalization.string("Periodic 无法发送提醒。请在“系统设置 > 通知”中允许通知。")
        case .failed:
            return AppLocalization.string("无法更新订阅提醒。请稍后重新打开主窗口再试。")
        }
    }

    private func reconcileNotifications() {
        isUpdatingNotifications = true
        Task { @MainActor in
            defer { isUpdatingNotifications = false }
            do {
                try await services.reconcileSubscriptionNotifications()
            } catch {
                self.error = PresentedError(error, title: AppLocalization.string("无法更新订阅提醒"))
            }
        }
    }

    private func requestNotificationAuthorization() {
        isUpdatingNotifications = true
        Task { @MainActor in
            defer { isUpdatingNotifications = false }
            do {
                try await services.requestSubscriptionNotificationAuthorization()
            } catch {
                self.error = PresentedError(error, title: AppLocalization.string("无法请求通知权限"))
            }
        }
    }

    private func openSystemNotificationSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        ) else { return }
        NSWorkspace.shared.open(url)
    }
}
