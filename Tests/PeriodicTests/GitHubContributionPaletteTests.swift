import Foundation
import Testing
@testable import Periodic

struct GitHubContributionPaletteTests {
    @Test func palettesMatchGitHubContributionThemeVariables() {
        #expect(GitHubContributionPalette(appearance: .light, contrast: .standard).levels == [
            0xEFF2F5, 0xACEEBB, 0x4AC26B, 0x2DA44E, 0x116329,
        ])
        #expect(GitHubContributionPalette(appearance: .dark, contrast: .standard).levels == [
            0x151B23, 0x033A16, 0x196C2E, 0x2EA043, 0x56D364,
        ])
        #expect(GitHubContributionPalette(appearance: .light, contrast: .increased).levels == [
            0xFFFFFF, 0x82E596, 0x26A148, 0x117F32, 0x024C1A,
        ])
        #expect(GitHubContributionPalette(appearance: .dark, contrast: .increased).levels == [
            0x010409, 0x007728, 0x02A232, 0x0AC740, 0x4AE168,
        ])
    }

    @Test func quartilesMapOnlyActualPositiveAmountsToGreenLevels() {
        let thresholds: [Decimal] = [10, 20, 30, 40]
        #expect(GitHubContributionPalette.level(for: 0, thresholds: thresholds) == 0)
        #expect(GitHubContributionPalette.level(for: 1, thresholds: thresholds) == 1)
        #expect(GitHubContributionPalette.level(for: 10, thresholds: thresholds) == 1)
        #expect(GitHubContributionPalette.level(for: 11, thresholds: thresholds) == 2)
        #expect(GitHubContributionPalette.level(for: 21, thresholds: thresholds) == 3)
        #expect(GitHubContributionPalette.level(for: 31, thresholds: thresholds) == 4)
        #expect(GitHubContributionPalette.level(for: 1_000, thresholds: thresholds) == 4)
    }
}
