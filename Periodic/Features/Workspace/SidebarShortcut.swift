struct SidebarShortcut: Sendable {
    let destination: AppDestination
    let key: Character

    static let all = zip(AppDestination.allCases, "123456").map {
        SidebarShortcut(destination: $0, key: $1)
    }
}
