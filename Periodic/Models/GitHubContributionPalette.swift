import Foundation

enum ContributionAppearance: Sendable {
    case light
    case dark
}

enum ContributionContrast: Sendable {
    case standard
    case increased
}

struct GitHubContributionPalette: Equatable, Sendable {
    let levels: [UInt32]
    let border: UInt32
    let borderAlpha: Double

    init(appearance: ContributionAppearance, contrast: ContributionContrast) {
        switch (appearance, contrast) {
        case (.light, .standard):
            levels = [0xEFF2F5, 0xACEEBB, 0x4AC26B, 0x2DA44E, 0x116329]
            border = 0x1F2328
            borderAlpha = 0.05
        case (.dark, .standard):
            levels = [0x151B23, 0x033A16, 0x196C2E, 0x2EA043, 0x56D364]
            border = 0x010409
            borderAlpha = 0.05
        case (.light, .increased):
            levels = [0xFFFFFF, 0x82E596, 0x26A148, 0x117F32, 0x024C1A]
            border = 0x010409
            borderAlpha = 1
        case (.dark, .increased):
            levels = [0x010409, 0x007728, 0x02A232, 0x0AC740, 0x4AE168]
            border = 0xFFFFFF
            borderAlpha = 1
        }
    }

    func color(at level: Int) -> UInt32 {
        levels[min(max(level, 0), levels.count - 1)]
    }

    static func level(for amount: Decimal, thresholds: [Decimal]) -> Int {
        guard amount > 0 else { return 0 }
        let quartile = thresholds.firstIndex { amount <= $0 } ?? max(0, thresholds.count - 1)
        return min(quartile + 1, 4)
    }
}
