import SwiftUI

struct SummaryMetricCard: View {
    let title: String
    let value: String
    var detail: String?
    let symbol: String
    var valueAccessibilityIdentifier: String?
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) {
                content
            }
            .buttonStyle(.plain)
            .accessibilityHint("打开对应列表")
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(AppLocalization.string(title))
            } icon: {
                Image(systemName: symbol)
            }
            .foregroundStyle(.secondary)
            valueText
            if let detail {
                Text(AppLocalization.string(detail)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .padding(14)
        .contentShape(.rect(cornerRadius: 14))
        .glassEffect(.regular.interactive(action != nil), in: .rect(cornerRadius: 14))
    }

    @ViewBuilder
    private var valueText: some View {
        let text = Text(value)
            .font(.system(.title, design: .rounded, weight: .semibold))
            .monospacedDigit()
        if let valueAccessibilityIdentifier {
            text.accessibilityIdentifier(valueAccessibilityIdentifier)
        } else {
            text
        }
    }
}
