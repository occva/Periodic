import SwiftUI

struct SettingsView: View {
    @AppStorage(PreferenceKey.language) private var language = AppLanguage.system
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label(AppLocalization.string("通用"), systemImage: "gearshape") }

            ExchangeRateSettingsView()
                .tabItem { Label(AppLocalization.string("汇率"), systemImage: "arrow.left.arrow.right") }

            DataSettingsView()
                .tabItem { Label(AppLocalization.string("数据"), systemImage: "externaldrive") }

            MCPSettingsView()
                .tabItem { Label("MCP", systemImage: "network") }

            UpdateSettingsView()
                .tabItem {
                    Label {
                        Text("更新", tableName: "Updates")
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
        }
        .id(language)
        .frame(width: 640, height: 560)
        .onAppear {
            AppLog.lifecycle.info("Settings window appeared")
        }
    }
}

#Preview {
    SettingsView()
        .environment(AppServices(inMemory: true))
        .environment(AppUpdateService())
}
