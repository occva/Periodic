import SwiftUI

struct SubscriptionPeriodHistoryView: View {
    @Environment(\.currencyDisplayStyle) private var currencyDisplayStyle
    @AppStorage(PreferenceKey.selectedCurrencies) private var selectedCurrenciesRaw = ""

    @State private var sharingPeriod: SubscriptionPeriodDTO?

    let rows: [SubscriptionPeriodRow]
    @Binding var draft: SubscriptionPeriodDraft?
    let isLoading: Bool
    let isSaving: Bool
    let isDeleting: Bool
    let onEdit: @MainActor (SubscriptionPeriodDTO) -> Void
    let onSave: @MainActor () -> Void
    let onCancel: @MainActor () -> Void
    let onDelete: @MainActor (SubscriptionPeriodDTO) -> Void

    var body: some View {
        if isLoading {
            ProgressView("正在读取订阅次数…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            ContentUnavailableView {
                Label("暂无订阅次数", systemImage: "calendar.badge.clock")
            } description: {
                Text("周期订阅具有完整开始和结束日期时会记录首次周期，也可以手动添加记录。")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            historyTable
                .safeAreaInset(edge: .top, alignment: .leading) {
                    if let draft, draft.isCreating, draft.kind != .lifetime {
                        Text(AppLocalization.string("新增相连的周期会扩展订阅有效期，不会自动记录付款。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .sheet(item: $sharingPeriod) { period in
                    VStack(spacing: 0) {
                        VStack(spacing: 8) {
                            Text("本期拼车价格")
                                .font(.title2.weight(.semibold))
                            Text(period.start.displayText + " – " + (period.end?.displayText ?? "—"))
                                .font(.body)
                        }
                        .padding(.top, 22)
                        .padding(.bottom, 18)

                        SubscriptionSharingSectionDivider()
                            .padding(.horizontal, 28)

                        if let plan = period.sharing, let money = period.money {
                            SubscriptionSharingView(
                                plan: plan,
                                myMoney: money,
                                presentationStyle: .periodSheet
                            )
                        }

                        Button("关闭") { sharingPeriod = nil }
                            .keyboardShortcut(.cancelAction)
                            .buttonStyle(.bordered)
                            .padding(.bottom, 18)
                    }
                    .frame(width: 560, height: 620)
                }
        }
    }

    private var historyTable: some View {
        Table(rows) {
            TableColumn(AppLocalization.string("订阅次数")) { row in
                editableText("\(row.sequence)", row: row)
            }
            .width(min: 50, ideal: 60)

            TableColumn(AppLocalization.string("周期")) { row in
                if isEditing(row) {
                    Picker("周期", selection: draftBinding(\.kind, fallback: .monthly)) {
                        ForEach(SubscriptionPeriodKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                } else {
                    VStack(alignment: .leading) {
                        editableText(row.cycleTitle, row: row)
                        if let period = row.period, period.sharing != nil {
                            Button("拼车价格") { sharingPeriod = period }
                                .buttonStyle(.link)
                        }
                    }
                }
            }
            .width(min: 80, ideal: 100)

            TableColumn(AppLocalization.string("开始时间")) { row in
                if isEditing(row) {
                    DatePicker(
                        "开始时间",
                        selection: draftBinding(\.startDate, fallback: Date()),
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .controlSize(.small)
                } else {
                    editableText(row.startTitle, row: row)
                }
            }
            .width(min: 120, ideal: 145)

            TableColumn(AppLocalization.string("结束时间")) { row in
                if isEditing(row) {
                    DatePicker(
                        "结束时间",
                        selection: draftBinding(\.endDate, fallback: Date()),
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .controlSize(.small)
                } else {
                    editableText(row.period?.end?.displayText ?? AppLocalization.string("永久有效"), row: row)
                }
            }
            .width(min: 120, ideal: 145)

            TableColumn(AppLocalization.string("本期价格")) { row in
                if isEditing(row) {
                    moneyEditor
                } else {
                    editableText(
                        row.period?.money?.displayText(style: currencyDisplayStyle) ?? "—",
                        row: row
                    )
                    .monospacedDigit()
                }
            }
            .width(min: 140, ideal: 170)

            TableColumn(AppLocalization.string("操作")) { row in
                actions(for: row)
            }
            .width(min: 110, ideal: 120)
        }
    }

    private var moneyEditor: some View {
        HStack(spacing: 6) {
            TextField(AppLocalization.string("金额"), text: draftBinding(\.amountText, fallback: ""))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()

            Picker(AppLocalization.string("币种"), selection: draftBinding(\.currency, fallback: .cny)) {
                ForEach(CurrencyPreferences.availableCurrencies(
                    from: selectedCurrenciesRaw,
                    including: draft?.currency
                )) { currency in
                    Text(currency.rawValue).tag(currency)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 70)
        }
    }

    private func editableText(_ text: String, row: SubscriptionPeriodRow) -> some View {
        Text(text)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                if let period = row.period {
                    onEdit(period)
                }
            }
    }

    @ViewBuilder
    private func actions(for row: SubscriptionPeriodRow) -> some View {
        if isEditing(row) {
            HStack(spacing: 6) {
                Button(AppLocalization.string("保存"), action: onSave)
                .buttonStyle(.borderless)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(isSaving)
                .help(AppLocalization.string("保存修改"))

                Button(AppLocalization.string("取消"), action: onCancel)
                .buttonStyle(.borderless)
                .disabled(isSaving)
                .help(AppLocalization.string("取消修改"))
            }
        } else if let period = row.period {
            HStack(spacing: 8) {
                Button(AppLocalization.string("编辑")) {
                    onEdit(period)
                }
                .buttonStyle(.borderless)
                .help(AppLocalization.string("编辑周期记录"))

                Button(AppLocalization.string("删除"), role: .destructive) {
                    onDelete(period)
                }
                .buttonStyle(.borderless)
                .help(AppLocalization.string("删除周期记录"))
            }
            .disabled(draft != nil || isDeleting)
        }
    }

    private func isEditing(_ row: SubscriptionPeriodRow) -> Bool {
        draft?.id == row.id
    }

    private func draftBinding<Value>(
        _ keyPath: WritableKeyPath<SubscriptionPeriodDraft, Value>,
        fallback: Value
    ) -> Binding<Value> {
        Binding(
            get: { draft?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                guard var updatedDraft = draft else { return }
                updatedDraft[keyPath: keyPath] = newValue
                draft = updatedDraft
            }
        )
    }
}
