import Foundation

enum AppDestination: String, CaseIterable, Identifiable {
    case dashboard
    case calendar
    case report
    case timeline
    case overview
    case templates

    var id: String { rawValue }
    static let defaultDestination = AppDestination.dashboard

    static func destination(for rawValue: String?) -> AppDestination {
        rawValue.flatMap(AppDestination.init(rawValue:)) ?? defaultDestination
    }

    static func normalizedRawValue(_ rawValue: String) -> String {
        destination(for: rawValue).rawValue
    }

    var titleKey: String {
        switch self {
        case .dashboard: "首页"
        case .calendar: "日历"
        case .report: "报告"
        case .timeline: "时间轴视图"
        case .overview: "表格视图"
        case .templates: "模板管理"
        }
    }

    var title: String { AppLocalization.string(titleKey) }

    var symbolName: String {
        switch self {
        case .dashboard: "house"
        case .calendar: "calendar"
        case .report: "chart.bar.xaxis"
        case .timeline: "calendar.day.timeline.leading"
        case .overview: "tablecells"
        case .templates: "square.grid.2x2"
        }
    }
}
