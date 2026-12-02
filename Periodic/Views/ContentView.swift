import SwiftUI

struct ContentView: View {
    @Environment(AppServices.self) private var services
    @Environment(AppWindowRouter.self) private var windowRouter
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @SceneStorage("window.instanceID") private var windowIDText = UUID().uuidString
    @SceneStorage("window.destination") private var destinationID = AppDestination.dashboard.rawValue
    @SceneStorage("window.sidebarVisible") private var sidebarVisible = true
    @State private var session = WindowSession(
        timelineRange: AppPreferenceValues.defaultTimelineRange
    )
    @State private var pendingTemplatePreset: SubscriptionTemplatePreset?
    @State private var pendingWindowRoute: MainWindowRoute?
    @State private var mcpApprovalOperation: MCPMutationOperation?
    @State private var mcpAuthorizationRequest: MCPConnectionAuthorizationRequest?

    private var windowID: UUID {
        UUID(uuidString: windowIDText) ?? UUID()
    }

    private var selection: Binding<AppDestination?> {
        Binding(
            get: { AppDestination(rawValue: destinationID) ?? .dashboard },
            set: { if let destination = $0 { destinationID = destination.rawValue } }
        )
    }

    private var columnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { sidebarVisible ? .all : .detailOnly },
            set: { sidebarVisible = $0 != .detailOnly }
        )
    }

    var body: some View {
        NavigationSplitView(columnVisibility: columnVisibility) {
            SidebarView(selection: selection)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 280)
        } detail: {
            DetailView(destination: selection.wrappedValue ?? .dashboard, session: session)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let warning = session.partialLoadWarning {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.regularMaterial)
                    }
                }
        }
        .animation(
            accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18),
            value: sidebarVisible
        )
        .frame(minWidth: 960, minHeight: 640)
        .background {
            WindowRegistrationView(windowID: windowID, router: windowRouter)
                .frame(width: 0, height: 0)
        }
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 8) {
                if !services.mcpServer.pendingAuthorizationRequests.isEmpty {
                    Button {
                        mcpAuthorizationRequest =
                            services.mcpServer.pendingAuthorizationRequests.first
                    } label: {
                        Label(
                            "MCP 连接请求（\(services.mcpServer.pendingAuthorizationRequests.count)）",
                            systemImage: "network.badge.shield.half.filled"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint("查看请求连接 Periodic 的应用和权限")
                }
                if !services.mcpServer.pendingOperations.isEmpty {
                    Button {
                        mcpApprovalOperation = services.mcpServer.pendingOperations.first
                    } label: {
                        Label(
                            "MCP 待确认（\(services.mcpServer.pendingOperations.count)）",
                            systemImage: "checkmark.shield"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint("查看并确认外部客户端提出的数据变更")
                }
            }
            .padding()
        }
        .focusedSceneValue(
            \.createSubscriptionAction,
            CreateSubscriptionAction {
                session.presentNewSubscription()
            }
        )
        .sheet(
            isPresented: Binding(
                get: { session.isPresentingSubscriptionEditor },
                set: { if !$0 { session.dismissEditor() } }
            ),
            onDismiss: { session.dismissEditor() }
        ) {
            let existing = session.editingSubscription
            let duplicate = session.duplicatingSubscription
            SubscriptionEditorView(
                subscription: existing,
                duplicate: duplicate,
                preset: existing == nil ? session.subscriptionEditorPreset : nil,
                availableSubscriptions: session.subscriptions
            ) { input, historyPolicy in
                if let existing {
                    try await services.subscriptionMutations.update(
                        input,
                        expectedRevision: existing.revision,
                        historyPolicy: historyPolicy
                    )
                } else {
                    _ = try await services.subscriptionMutations.create(
                        input,
                        historyPolicy: duplicate == nil
                            ? .recordInitialPeriod
                            : .skipInitialPeriod
                    )
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { session.isPresentingSubscriptionDetail },
                set: { if !$0 { session.dismissDetails() } }
            ),
            onDismiss: { session.dismissDetails() }
        ) {
            if let subscription = session.detailSubscription {
                SubscriptionDetailView(
                    subscription: subscription,
                    availableSubscriptions: session.subscriptions,
                    onEditSubscription: {
                        session.dismissDetails()
                        Task { @MainActor in
                            await Task.yield()
                            session.presentEditor(for: subscription.id)
                        }
                    },
                    onOpenSubscription: { id in
                        session.dismissDetails()
                        Task { @MainActor in
                            await Task.yield()
                            session.presentDetails(for: id)
                        }
                    },
                    loadDetail: { id in
                        guard let store = services.subscriptionStore else {
                            throw ContentViewError.storeUnavailable
                        }
                        return try await store.fetchDetail(for: id)
                    },
                    addPeriod: { input in
                        try await services.subscriptionMutations.addPeriod(input)
                    },
                    updatePeriod: { input in
                        try await services.subscriptionMutations.updatePeriod(input)
                    },
                    deletePeriod: { input in
                        try await services.subscriptionMutations.deletePeriod(input)
                    },
                    addPayment: { input in
                        try await services.subscriptionMutations.addPayment(input)
                    },
                    updatePayment: { input in
                        try await services.subscriptionMutations.updatePayment(input)
                    },
                    deletePayment: { input in
                        try await services.subscriptionMutations.deletePayment(input)
                    },
                    confirmAutomaticRenewal: { request in
                        _ = try await services.subscriptionMutations.renew(request)
                    },
                    markAutomaticRenewalNotRenewed: { request in
                        try await services.subscriptionMutations.markNotRenewed(request)
                    }
                )
            }
        }
        .sheet(
            isPresented: Binding(
                get: { session.isPresentingTemplateLibrary },
                set: { if !$0 { session.dismissTemplateLibrary() } }
            ),
            onDismiss: {
                session.dismissTemplateLibrary()
                guard let preset = pendingTemplatePreset else { return }
                pendingTemplatePreset = nil
                session.presentNewSubscription(preset: preset)
            }
        ) {
            TemplateLibraryView(
                presentation: .sheet,
                onSelectPreset: { preset in
                    pendingTemplatePreset = preset
                    session.dismissTemplateLibrary()
                }
            ) { input in
                _ = try await services.subscriptionMutations.create(input)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { session.isPresentingReminderCenter },
                set: { if !$0 { session.dismissReminderCenter() } }
            ),
            onDismiss: { session.dismissReminderCenter() }
        ) {
            SubscriptionReminderCenterView(
                initialScope: session.reminderCenterScope,
                reminderItems: session.reminderItems,
                referenceDate: session.referenceDate,
                previewRenewal: session.renewalPreview(for:),
                confirmRenewal: { request in
                    _ = try await services.confirmAutomaticRenewal(request)
                },
                markNotRenewed: { request in
                    try await services.markAutomaticRenewalNotRenewed(request)
                },
                onDetails: { id in
                    session.dismissReminderCenter()
                    Task { @MainActor in
                        await Task.yield()
                        session.presentDetails(for: id)
                    }
                }
            )
        }
        .sheet(
            item: Binding(
                get: { session.dashboardMetricScope },
                set: { scope in
                    if scope == nil {
                        session.dismissDashboardMetricList()
                    }
                }
            ),
            onDismiss: { session.dismissDashboardMetricList() }
        ) { scope in
            DashboardMetricDrilldownView(
                scope: scope,
                items: session.dashboardMetricItems(for: scope),
                referenceDate: session.referenceDate,
                onDetails: { id in
                    session.dismissDashboardMetricList()
                    Task { @MainActor in
                        await Task.yield()
                        session.presentDetails(for: id)
                    }
                }
            )
        }
        .sheet(item: $mcpApprovalOperation) { operation in
            MCPApprovalView(operation: operation)
        }
        .sheet(item: $mcpAuthorizationRequest) { request in
            MCPConnectionAuthorizationView(request: request)
        }
        .task {
            await session.loadInitialData(using: services)
            applyPendingWindowRoute()
            receiveNotificationSelection()
            presentPendingMCPAuthorizationIfNeeded()
        }
        .onChange(of: services.subscriptionDataVersion) { _, _ in
            Task { @MainActor in
                await session.reload(using: services)
                applyPendingWindowRoute()
            }
        }
        .onChange(of: windowRouter.routeRevision) { _, _ in
            receiveWindowRoute()
        }
        .onChange(of: services.subscriptionNotifications.selection.subscriptionID) { _, _ in
            receiveNotificationSelection()
        }
        .onChange(of: services.mcpServer.pendingAuthorizationRequests) { _, _ in
            presentPendingMCPAuthorizationIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { @MainActor in
                    await session.reload(using: services, reason: .dateContextChange)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { @MainActor in
                await session.reload(using: services, reason: .dateContextChange)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in
            Task { @MainActor in
                await session.reload(using: services, reason: .dateContextChange)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            Task { @MainActor in
                await session.reload(using: services, reason: .dateContextChange)
            }
        }
        .errorAlert(
            Binding(
                get: { session.loadError },
                set: { session.loadError = $0 }
            )
        )
        .onAppear {
            AppLog.lifecycle.info("Main window appeared")
            receiveWindowRoute()
        }
    }

    private func receiveWindowRoute() {
        guard let route = windowRouter.consumeRoute(for: windowID) else { return }
        pendingWindowRoute = route
        applyPendingWindowRoute()
    }

    private func receiveNotificationSelection() {
        guard let id = services.subscriptionNotifications.selection.consume() else { return }
        pendingWindowRoute = .subscriptionDetails(id)
        applyPendingWindowRoute()
    }

    private func presentPendingMCPAuthorizationIfNeeded() {
        guard mcpAuthorizationRequest == nil,
              let request = services.mcpServer.pendingAuthorizationRequests.first else {
            return
        }
        mcpAuthorizationRequest = request
    }

    private func applyPendingWindowRoute() {
        guard let route = pendingWindowRoute else { return }
        switch route {
        case .dashboard(let dueHorizon):
            destinationID = AppDestination.dashboard.rawValue
            if let dueHorizon {
                session.dueHorizon = dueHorizon
            }
            pendingWindowRoute = nil
        case .overview:
            destinationID = AppDestination.overview.rawValue
            pendingWindowRoute = nil
        case .subscriptionDetails(let id):
            destinationID = AppDestination.overview.rawValue
            if session.tryPresentDetails(for: id) {
                pendingWindowRoute = nil
            } else if session.hasLoadedSubscriptions {
                pendingWindowRoute = nil
                session.loadError = PresentedError(
                    ContentViewError.subscriptionNotFound,
                    title: "无法打开订阅"
                )
            }
        case .newSubscription:
            destinationID = AppDestination.dashboard.rawValue
            session.presentNewSubscription()
            pendingWindowRoute = nil
        case .templateLibrary:
            destinationID = AppDestination.templates.rawValue
            pendingWindowRoute = nil
        }
    }
}

private enum ContentViewError: LocalizedError {
    case storeUnavailable
    case subscriptionNotFound

    var errorDescription: String? {
        switch self {
        case .storeUnavailable:
            "订阅数据库尚未就绪。"
        case .subscriptionNotFound:
            "该订阅已被删除或不再存在。菜单栏将在下次更新后移除它。"
        }
    }
}

#Preview {
    ContentView()
        .environment(AppServices())
        .environment(AppWindowRouter())
}
