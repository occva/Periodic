import SwiftUI

struct DataSettingsView: View {
    @Environment(AppServices.self) private var services
    @State private var feature = DataExchangeFeature()

    var body: some View {
        Form {
            Section(AppLocalization.string("Periodic 数据包")) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(AppLocalization.string("备份与迁移"), systemImage: "externaldrive")
                        .font(.headline)
                    Text(AppLocalization.string("完整备份包含订阅、周期与消费历史、消费截图、用户模板、分类、设置和本地图片。导入前会先显示新增、冲突和跳过数量。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button(AppLocalization.string("导入数据")) { feature.requestImport() }
                    Button(AppLocalization.string("导出完整备份")) {
                        feature.requestExport(
                            using: services.dataExchange,
                            terminationGuard: services.terminationGuard
                        )
                    }
                }
                .disabled(feature.isBusy)
            }

        }
        .formStyle(.grouped)
        .dataExchangePresentation(
            feature: feature,
            services: services,
            onImported: {
                services.notifySubscriptionDataChanged()
                services.notifyTemplateDataChanged()
            }
        )
    }
}
