import SwiftUI

struct ExchangeRateSettingsView: View {
    private enum CurrencyScope: String, CaseIterable, Identifiable {
        case selected
        case all

        var id: String { rawValue }
        var title: String {
            AppLocalization.string(self == .selected ? "已选" : "全部")
        }
    }

    @Environment(AppServices.self) private var services
    @AppStorage(PreferenceKey.defaultCurrency) private var defaultCurrency = CurrencyCode.cny
    @AppStorage(PreferenceKey.exchangeRateBaseCurrency) private var baseCurrency = CurrencyCode.cny
    @AppStorage(PreferenceKey.selectedCurrencies) private var selectedCurrenciesRaw = ""
    @State private var feature = ExchangeRateSettingsFeature()
    @State private var searchText = ""
    @State private var scope = CurrencyScope.selected

    private var selectedCurrencies: [CurrencyCode] {
        CurrencyPreferences.selectedCurrencies(from: selectedCurrenciesRaw)
    }

    private var visibleRows: [ExchangeRateRow] {
        let selected = Set(selectedCurrencies.map(\.rawValue))
        return feature.catalog?.rows.filter {
            $0.matches(searchText, locale: AppLocalization.activeLocale)
                && (scope == .all || selected.contains($0.currencyCode))
        } ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            controls
            status
            rateTable
        }
        .padding(16)
        .task(id: baseCurrency) {
            await feature.load(using: services.exchangeRates, baseCurrency: baseCurrency)
        }
    }

    private var controls: some View {
        HStack {
            Picker(AppLocalization.string("范围"), selection: $scope) {
                ForEach(CurrencyScope.allCases) { option in
                    Text(AppLocalization.string(option.title)).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 110)

            Picker(AppLocalization.string("基准货币"), selection: $baseCurrency) {
                ForEach(selectedCurrencies) { currency in
                    Text(currency.rawValue).tag(currency)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 150)

            TextField(AppLocalization.string("搜索币种"), text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 190)
                .accessibilityIdentifier("exchange-rate-search-field")

            Spacer()

            Button {
                Task {
                    await feature.refresh(
                        using: services.exchangeRates,
                        baseCurrency: baseCurrency
                    )
                }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .disabled(feature.isLoading)
            .keyboardShortcut("r", modifiers: [.command])
            .accessibilityIdentifier("exchange-rate-refresh-button")
        }
    }

    @ViewBuilder
    private var status: some View {
        if let catalog = feature.catalog {
            HStack(spacing: 6) {
                Text("Frankfurter v2")
                Text(AppLocalization.format("最新数据日期 %@", catalog.latestDate))
                Text(AppLocalization.format(
                    "本地更新 %@",
                    catalog.fetchedAt.formatted(
                        .dateTime.year().month().day().hour().minute()
                            .locale(AppLocalization.activeLocale)
                    )
                ))
                if catalog.isStale {
                    Text(AppLocalization.string("缓存数据"))
                }
                Spacer()
                Text(AppLocalization.format("共 %d 种", catalog.rows.count))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        } else if feature.isLoading {
            ProgressView(AppLocalization.string("正在下载完整汇率列表…"))
                .controlSize(.small)
        } else {
            Text(AppLocalization.string("尚无本地汇率数据"))
                .font(.callout)
                .foregroundStyle(.secondary)
        }

        if !CurrencyPreferences.canEditSelectedCurrencies() {
            Text(AppLocalization.string("样本模式固定启用全部样本币种，不会修改正式币种偏好。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if let error = feature.error {
            Label(error.message, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
        }
    }

    private var rateTable: some View {
        Table(visibleRows) {
            TableColumn("") { row in
                if let currency = CurrencyCode(rawValue: row.currencyCode) {
                    Toggle(AppLocalization.format("选择 %@", row.currencyCode), isOn: selectionBinding(for: currency))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .disabled(
                            !CurrencyPreferences.canEditSelectedCurrencies()
                                || isOnlySelectedCurrency(currency)
                        )
                }
            }
            .width(28)

            TableColumn(AppLocalization.string("币种")) { row in
                Text(row.currencyCode)
                    .font(.body.monospaced())
            }
            .width(min: 70, ideal: 90, max: 110)

            TableColumn(AppLocalization.string("名称")) { row in
                Text(row.localizedName(locale: AppLocalization.activeLocale))
            }

            TableColumn(AppLocalization.string("数据日期")) { row in
                Text(row.date)
                    .monospacedDigit()
            }
            .width(min: 90, ideal: 100, max: 110)

            TableColumn(AppLocalization.format("1 %@ 可兑换", baseCurrency.rawValue)) { row in
                Text(formatRate(row.rate))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 130, ideal: 170)
        }
        .overlay {
            if feature.catalog != nil, visibleRows.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .accessibilityIdentifier("exchange-rate-table")
    }

    private func formatRate(_ rate: Decimal) -> String {
        let formatter = NumberFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 8
        return formatter.string(from: NSDecimalNumber(decimal: rate))
            ?? NSDecimalNumber(decimal: rate).stringValue
    }

    private func selectionBinding(for currency: CurrencyCode) -> Binding<Bool> {
        Binding(
            get: { selectedCurrencies.contains(currency) },
            set: { isSelected in
                guard CurrencyPreferences.canEditSelectedCurrencies() else { return }
                var updated = Set(selectedCurrencies)
                if isSelected {
                    updated.insert(currency)
                } else if updated.count > 1 {
                    updated.remove(currency)
                }
                selectedCurrenciesRaw = CurrencyPreferences.storedValue(for: updated)
                if !updated.contains(baseCurrency), let replacement = updated.sorted(by: {
                    $0.rawValue < $1.rawValue
                }).first {
                    baseCurrency = replacement
                }
                if !updated.contains(defaultCurrency), let replacement = updated.sorted(by: {
                    $0.rawValue < $1.rawValue
                }).first {
                    defaultCurrency = replacement
                }
            }
        )
    }

    private func isOnlySelectedCurrency(_ currency: CurrencyCode) -> Bool {
        selectedCurrencies.count == 1 && selectedCurrencies.contains(currency)
    }
}
