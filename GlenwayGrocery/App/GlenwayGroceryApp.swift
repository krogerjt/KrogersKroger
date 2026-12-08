import SwiftUI
import SwiftData
import BackgroundTasks

@main
struct GlenwayGroceryApp: App {
    static let refreshTaskId = "com.krogerjt.GlenwayGrocery.refresh"
    let container: ModelContainer

    init() {
        container = try! ModelContainer(for: GroceryItem.self, AisleMemory.self, PurchaseRecord.self)
        let container = container
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTaskId, using: nil) { task in
            Self.scheduleRefresh()
            let work = Task { @MainActor in
                _ = await GroceryStore(context: container.mainContext).refreshPrices()
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .onAppear {
                    Notifier.requestPermission()
                    Self.scheduleRefresh()
                }
        }
        .modelContainer(container)
    }

    /// Ask iOS to refresh prices for watched items around 7 AM each day.
    static func scheduleRefresh() {
        let req = BGAppRefreshTaskRequest(identifier: refreshTaskId)
        var next = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 7), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(86_400)
        if next.timeIntervalSinceNow < 3600 { next = next.addingTimeInterval(86_400) }
        req.earliestBeginDate = next
        try? BGTaskScheduler.shared.submit(req)
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            ListScreen()
                .tabItem { Label("List", systemImage: "checklist") }
            AssistantScreen()
                .tabItem { Label("Assistant", systemImage: "sparkles") }
            SettingsScreen()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}
