import SwiftUI
import BackgroundTasks
import StressCore

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // 背景冷啟動時同步就緒通知代理與類別，確保推播能即時觸發
        NotificationManager.shared.registerCategories()

        #if !targetEnvironment(simulator)
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: StressSyncCoordinator.appRefreshTaskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                StressSyncCoordinator.shared.handleAppRefresh(refreshTask)
            }
        }

        StressSyncCoordinator.shared.startBackgroundMonitoring()
        #endif

        return true
    }
}

@main
struct PassiveStressTrackerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG && targetEnvironment(simulator)
        MockDataSeeder.seedIfNeeded()
        #endif

        WatchConfigSync.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            IOSDashboardView()
        }
        .onChange(of: scenePhase) { _, newPhase in
            #if !targetEnvironment(simulator)
            if newPhase == .background {
                StressSyncCoordinator.shared.scheduleAppRefresh()
            }
            #endif
        }
    }
}
