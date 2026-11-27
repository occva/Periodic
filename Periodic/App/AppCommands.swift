import SwiftUI

struct AppCommands: Commands {
    let updates: AppUpdateService
    @AppStorage(PreferenceKey.language) private var language = AppLanguage.system
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @FocusedValue(\.createSubscriptionAction) private var createSubscription

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(AppLocalization.format("关于 %@", AppConfiguration.displayName)) {
                NSApplication.shared.orderFrontStandardAboutPanel(nil)
            }
            Divider()
            Button(action: updates.checkForUpdates) {
                Text("检查更新…", tableName: "Updates")
            }
            .disabled(!updates.canCheckForUpdates)
            .environment(\.locale, language.locale)
            if updates.isWaitingToRestart {
                Button(action: updates.resumePendingInstallation) {
                    Text("完成编辑并重启更新", tableName: "Updates")
                }
                .environment(\.locale, language.locale)
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button(AppLocalization.string("设置…", language: language)) {
                openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .appVisibility) {
            Button(AppLocalization.format("隐藏 %@", AppConfiguration.displayName)) {
                NSApplication.shared.hide(nil)
            }
            .keyboardShortcut("h", modifiers: .command)
            Button(AppLocalization.string("隐藏其他")) {
                NSApplication.shared.hideOtherApplications(nil)
            }
            .keyboardShortcut("h", modifiers: [.command, .option])
            Button(AppLocalization.string("全部显示")) {
                NSApplication.shared.unhideAllApplications(nil)
            }
        }
        CommandGroup(replacing: .appTermination) {
            Button(AppLocalization.format("退出 %@", AppConfiguration.displayName)) {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("新建订阅") {
                createSubscription?()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(createSubscription == nil)

            Button("新建窗口") {
                openWindow(id: AppConfiguration.mainWindowID)
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        }
    }
}
