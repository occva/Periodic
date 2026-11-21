import Testing
@testable import Periodic

struct MCPApprovalDiffTests {
    @Test func alignsFieldsAndSeparatesChangedFromUnchangedRows() throws {
        let diff = MCPApprovalDiff(
            before: [
                "名称：演示订阅",
                "金额：CNY 18.88",
                "备注：第一行"
            ],
            after: [
                "名称：演示订阅",
                "金额：CNY 18.88",
                "备注：第一行\n新领取了 7 天免费会员。"
            ]
        )

        #expect(diff.changedRows.count == 1)
        #expect(diff.unchangedRows.count == 2)
        let changed = try #require(diff.changedRows.first)
        #expect(changed.kind == .modified)
        #expect(changed.before?.field == "备注")
        #expect(changed.before?.value == "第一行")
        #expect(changed.after?.value == "第一行\n新领取了 7 天免费会员。")
    }

    @Test func representsAddedAndRemovedFieldsOnOnlyOneSide() throws {
        let added = MCPApprovalDiff(before: [], after: ["名称：新增订阅"])
        let addedRow = try #require(added.changedRows.first)
        #expect(addedRow.kind == .added)
        #expect(addedRow.before == nil)
        #expect(addedRow.after?.displayText == "名称：新增订阅")

        let removed = MCPApprovalDiff(before: ["名称：删除订阅"], after: [])
        let removedRow = try #require(removed.changedRows.first)
        #expect(removedRow.kind == .removed)
        #expect(removedRow.before?.displayText == "名称：删除订阅")
        #expect(removedRow.after == nil)
    }

    @Test func pairsRenamedUnmatchedFieldsForCompactSideBySideComparison() throws {
        let diff = MCPApprovalDiff(
            before: ["当前到期日：2026-12-16", "当前金额：CNY 18.88"],
            after: ["新周期：2026-12-17 至 2027-01-16", "报价：CNY 18.88"]
        )

        #expect(diff.changedRows.count == 2)
        #expect(diff.changedRows.allSatisfy { $0.kind == .modified })
        #expect(diff.changedRows[0].before?.field == "当前到期日")
        #expect(diff.changedRows[0].after?.field == "新周期")
        #expect(diff.changedRows[1].before?.field == "当前金额")
        #expect(diff.changedRows[1].after?.field == "报价")
    }
}
