import BackgroundTasks
import SwiftUI

@main
struct GlucoPulsePartnerApp: App {
    @StateObject private var store = PartnerStore.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: PartnerStore.bgRefreshTaskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                await PartnerStore.shared.handleBackgroundRefresh(refreshTask)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            TabView {
                PartnerDashboardView()
                    .tabItem {
                        Label("Ross · Live", systemImage: "heart.text.square.fill")
                    }

                PartnerPumpLogView()
                    .tabItem {
                        Label("t:slim X2 Log", systemImage: "drop.transmission")
                    }

                PartnerSettingsView()
                    .tabItem {
                        Label("Alerts", systemImage: "bell.badge.fill")
                    }
            }
            .tint(PartnerTheme.tint)
            .environmentObject(store)
            .preferredColorScheme(.dark)
            .task {
                await store.refreshAll()
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    Task { @MainActor in
                        await store.refreshAll()
                    }
                case .background:
                    store.scheduleNextBackgroundRefresh()
                default:
                    break
                }
            }
        }
    }
}
