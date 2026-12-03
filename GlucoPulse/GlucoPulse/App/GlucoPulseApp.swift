import BackgroundTasks
import SwiftUI

@main
struct GlucoPulseApp: App {
    @StateObject private var store = GlucoStore.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: GlucoStore.bgRefreshTaskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                await GlucoStore.shared.handleBackgroundAppRefresh(refreshTask)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            TabView {
                DashboardView()
                    .tabItem {
                        Label("Dashboard", systemImage: "waveform.path.ecg.rectangle.fill")
                    }

                PumpHistoryView()
                    .tabItem {
                        Label("t:slim X2 & BLE", systemImage: "drop.transmission")
                    }

                SettingsView()
                    .tabItem {
                        Label("Sources", systemImage: "gearshape.fill")
                    }
            }
            .tint(GlucoTheme.tint)
            .environmentObject(store)
            .preferredColorScheme(.dark)
            .task {
                await store.refreshAll()
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .active:
                    Task { @MainActor in
                        await store.handleAppBecameActive()
                    }
                case .background:
                    store.handleAppEnteredBackground()
                default:
                    break
                }
            }
        }
    }
}
