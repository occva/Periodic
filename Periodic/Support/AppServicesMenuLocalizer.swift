import AppKit

@MainActor
enum AppServicesMenuLocalizer {
    static func apply(language: AppLanguage) {
        for delay in [0.0, 0.2, 0.75] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }
                appMenu.items.first(where: { $0.submenu === NSApp.servicesMenu })?.title =
                    AppLocalization.string("服务", language: language)
            }
        }
    }
}
