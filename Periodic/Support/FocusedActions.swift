import SwiftUI

struct CreateSubscriptionAction {
    let perform: @MainActor () -> Void

    @MainActor
    func callAsFunction() {
        perform()
    }
}

private struct CreateSubscriptionActionKey: FocusedValueKey {
    typealias Value = CreateSubscriptionAction
}

private struct SidebarSelectionKey: FocusedValueKey {
    typealias Value = Binding<AppDestination?>
}

extension FocusedValues {
    var createSubscriptionAction: CreateSubscriptionAction? {
        get { self[CreateSubscriptionActionKey.self] }
        set { self[CreateSubscriptionActionKey.self] = newValue }
    }

    var sidebarSelection: Binding<AppDestination?>? {
        get { self[SidebarSelectionKey.self] }
        set { self[SidebarSelectionKey.self] = newValue }
    }
}
