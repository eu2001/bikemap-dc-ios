import Foundation
import BackgroundTasks
import UserNotifications
import Supabase

/// iOS counterpart of Android's WorkManager poll — belt-and-suspenders backup
/// for APNs (which is already the primary delivery path on iOS). Registers a
/// `BGAppRefreshTask` that wakes the app a few times a day, polls Supabase
/// for new community-alert notification rows since the last watermark, and
/// posts a local banner for each one.
///
/// iOS decides exactly when to fire — typically once an hour at most, less
/// often if the user rarely opens the app. There's no way to force a strict
/// 15-min interval like Android, but APNs covers the instant-delivery case.
enum BackgroundPoll {

    static let taskIdentifier = "com.bikemap.dc.communityAlertPoll"
    private static let lastSeenKey = "communityAlertPoll.lastSeenISO"

    /// Call once from app launch (BikeMapDCApp.init).
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier,
                                        using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            handleRefresh(task: refresh)
        }
    }

    /// Schedule (or re-schedule) the next refresh. Call after register() and
    /// every time the task finishes so iOS keeps the schedule rolling.
    static func schedule(after seconds: TimeInterval = 60 * 60) {
        let req = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        req.earliestBeginDate = Date(timeIntervalSinceNow: seconds)
        do {
            try BGTaskScheduler.shared.submit(req)
        } catch {
            print("BackgroundPoll schedule error: \(error)")
        }
    }

    /// Cancel pending refresh tasks (e.g. on logout).
    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
    }

    // MARK: - Handler

    private static func handleRefresh(task: BGAppRefreshTask) {
        // Always reschedule so the chain keeps going.
        schedule()

        let workItem = Task {
            await poll()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { workItem.cancel() }
    }

    private static func poll() async {
        guard let userId = supabase.auth.currentUser?.id else { return }
        let defaults = UserDefaults.standard
        // First-ever run: anchor at "now − 1h" so we don't replay old history.
        let lastSeenIso = defaults.string(forKey: lastSeenKey)
            ?? ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600))
        // Saved even when nothing is new: iOS often runs this late, and a
        // window that moves with the clock would lose what came between.
        defaults.set(lastSeenIso, forKey: lastSeenKey)

        struct Row: Decodable {
            let id: String
            let type: String
            let title: String
            let body: String?
            let created_at: String
        }

        do {
            let rows: [Row] = try await supabase
                .from("notifications")
                .select("id,type,title,body,created_at")
                .eq("user_id", value: userId)
                .gt("created_at", value: lastSeenIso.replacingOccurrences(of: "+00:00", with: "Z"))
                .is("read_at", value: nil)
                .order("created_at", ascending: true)
                .limit(20)
                .execute()
                .value

            guard !rows.isEmpty else { return }

            for r in rows {
                let content = UNMutableNotificationContent()
                let isFurto = r.type == "furto_alert"
                content.title = isFurto && !r.title.hasPrefix("🚨")
                    ? "🚨 \(r.title)"
                    : r.title
                content.body = r.body ?? ""
                content.userInfo = ["type": r.type]
                content.sound = isFurto
                    ? UNNotificationSound(named: UNNotificationSoundName("crow_caw.caf"))
                    : .default
                let req = UNNotificationRequest(
                    identifier: "poll_\(r.id)",
                    content: content,
                    trigger: nil // deliver immediately
                )
                try? await UNUserNotificationCenter.current().add(req)
            }

            // Advance the watermark.
            if let newest = rows.last?.created_at {
                defaults.set(newest, forKey: lastSeenKey)
            }
        } catch {
            print("BackgroundPoll error: \(error)")
        }
    }
}
