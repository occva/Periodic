import Foundation

struct MCPApprovalDiff: Equatable, Sendable {
    struct Detail: Equatable, Sendable {
        let field: String?
        let value: String

        var displayText: String {
            guard let field else { return value }
            return "\(field)：\(value)"
        }
    }

    struct Row: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case unchanged
            case modified
            case added
            case removed
        }

        let before: Detail?
        let after: Detail?
        let kind: Kind
    }

    let rows: [Row]

    var changedRows: [Row] {
        rows.filter { $0.kind != .unchanged }
    }

    var unchangedRows: [Row] {
        rows.filter { $0.kind == .unchanged }
    }

    init(before: [String], after: [String]) {
        let beforeItems = Self.identify(before)
        let afterItems = Self.identify(after)
        let afterByIdentity = Dictionary(uniqueKeysWithValues: afterItems.map { ($0.identity, $0.detail) })
        let matchedIdentities = Set(beforeItems.map(\.identity)).intersection(afterByIdentity.keys)
        let unmatchedAfter = afterItems.filter { !matchedIdentities.contains($0.identity) }
        var unmatchedAfterIndex = 0
        var result: [Row] = []

        for item in beforeItems {
            if let afterDetail = afterByIdentity[item.identity] {
                result.append(Row(
                    before: item.detail,
                    after: afterDetail,
                    kind: item.detail == afterDetail ? .unchanged : .modified
                ))
            } else if unmatchedAfterIndex < unmatchedAfter.count {
                let afterDetail = unmatchedAfter[unmatchedAfterIndex].detail
                unmatchedAfterIndex += 1
                result.append(Row(before: item.detail, after: afterDetail, kind: .modified))
            } else {
                result.append(Row(before: item.detail, after: nil, kind: .removed))
            }
        }

        for item in unmatchedAfter.dropFirst(unmatchedAfterIndex) {
            result.append(Row(before: nil, after: item.detail, kind: .added))
        }

        rows = result
    }

    private struct IdentifiedDetail {
        let identity: String
        let detail: Detail
    }

    private static func identify(_ values: [String]) -> [IdentifiedDetail] {
        var occurrences: [String: Int] = [:]
        return values.map { value in
            let detail = parse(value)
            let baseIdentity = detail.field.map { "field:\($0)" } ?? "text:\(detail.value)"
            let occurrence = occurrences[baseIdentity, default: 0]
            occurrences[baseIdentity] = occurrence + 1
            return IdentifiedDetail(
                identity: "\(baseIdentity)#\(occurrence)",
                detail: detail
            )
        }
    }

    private static func parse(_ value: String) -> Detail {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let separatorIndex = normalized.firstIndex(of: "：")
            ?? normalized.firstIndex(of: ":")
        guard let separatorIndex else {
            return Detail(field: nil, value: normalized)
        }

        let field = normalized[..<separatorIndex]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let valueStart = normalized.index(after: separatorIndex)
        let fieldValue = normalized[valueStart...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !field.isEmpty else {
            return Detail(field: nil, value: normalized)
        }
        return Detail(field: field, value: fieldValue)
    }
}
