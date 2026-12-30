import AppKit
import CryptoKit
import Foundation
import OSLog
import UserNotifications

enum TaskNotificationPermission {
    case undetermined, allowed, denied
}

enum TaskReminderChange {
    case preserve
    case set(TaskDay?)

    func validate(today: TaskDay) throws {
        if case .set(let day?) = self, day < today {
            throw PrismError.message("Choose today or a future date for the reminder.")
        }
    }
}

struct TaskNotice: Equatable {
    enum Kind: String {
        case due, reminder

        var title: String {
            switch self {
            case .due: return "Task due today"
            case .reminder: return "Task reminder"
            }
        }
    }

    let id: String
    let day: TaskDay
    let kind: Kind
    let taskTitle: String

    static func plan(account: String, snapshot: TaskSnapshot, reminders: [TaskKey: TaskDay], today: TaskDay) -> [Self] {
        var notices: [Self] = []
        for list in snapshot.lists {
            for task in snapshot.tasks[list.id] ?? [] where !task.isDone {
                let key = TaskKey(listID: list.id, taskID: task.id)
                let dates: [(Kind, TaskDay?)] = [(.due, task.dueDay), (.reminder, reminders[key])]
                for (kind, date) in dates {
                    guard let day = date, day >= today else { continue }
                    let fields = [account, key.listID, key.taskID, kind.rawValue, day.key]
                    let encoded = fields.map { "\($0.utf8.count):\($0)" }.joined()
                    let hash = SHA256.hash(data: Data(encoded.utf8)).map { String(format: "%02x", $0) }.joined()
                    notices.append(Self(id: "prism-task-" + hash,
                                        day: day, kind: kind, taskTitle: task.title))
                }
            }
        }
        return notices.sorted { ($0.day, $0.id) < ($1.day, $1.id) }
    }

    func morning(calendar: Calendar) -> Date? {
        day.date(calendar: calendar).flatMap {
            calendar.date(bySettingHour: 9, minute: 0, second: 0, of: $0)
        }
    }
}

struct PendingTaskNotice {
    let title: String
    let fireDate: Date
    let isImmediate: Bool
}

@MainActor
protocol TaskNotificationDelivery {
    func permission(requestIfNeeded: Bool) async -> TaskNotificationPermission
    func pending(for account: String) async -> [String: PendingTaskNotice]
    func schedule(_ notice: TaskNotice, for account: String, at date: Date, immediate: Bool, calendar: Calendar) async throws
    func cancel(_ identifiers: [String])
}

@MainActor
struct MacTaskNotificationDelivery: TaskNotificationDelivery {
    private let center = UNUserNotificationCenter.current()

    func permission(requestIfNeeded: Bool) async -> TaskNotificationPermission {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return .allowed
        case .notDetermined:
            guard requestIfNeeded else { return .undetermined }
            do {
                return try await center.requestAuthorization(options: [.alert, .sound]) ? .allowed : .denied
            } catch {
                return .undetermined
            }
        case .denied: return .denied
        @unknown default: return .denied
        }
    }

    func pending(for account: String) async -> [String: PendingTaskNotice] {
        let requests = await center.pendingNotificationRequests()
        return Dictionary(uniqueKeysWithValues: requests.compactMap { request in
            guard request.identifier.hasPrefix("prism-task-"), request.content.userInfo["account"] as? String == account,
                  let time = (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
                    ?? (request.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate() else { return nil }
            return (request.identifier, PendingTaskNotice(title: request.content.body, fireDate: time,
                                                          isImmediate: request.trigger is UNTimeIntervalNotificationTrigger))
        })
    }

    func schedule(_ notice: TaskNotice, for account: String, at date: Date, immediate: Bool, calendar: Calendar) async throws {
        let content = UNMutableNotificationContent()
        content.title = notice.kind.title
        content.body = notice.taskTitle
        content.sound = .default
        content.threadIdentifier = "prism-tasks"
        content.userInfo = ["account": account]

        let trigger: UNNotificationTrigger
        if immediate {
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        } else {
            let components = calendar.dateComponents([.era, .year, .month, .day, .hour, .minute], from: date)
            trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        }
        try await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: trigger))
    }

    func cancel(_ identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}

final class PrismNotificationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

@MainActor
final class TaskNotifications {
    private struct Scheduled: Codable {
        let day: String
        let fireDate: Date
    }

    private let delivery: any TaskNotificationDelivery
    private let defaults: UserDefaults
    private let now: () -> Date
    private let calendar: () -> Calendar
    private var entries: [String: [String: Scheduled]]
    private var plans: [String: [TaskNotice]] = [:]
    private var updates = Set<String>()
    private var worker: Task<Void, Never>?
    private var permissionCheck: (requestsAccess: Bool, task: Task<TaskNotificationPermission, Never>)?
    private(set) var permission: TaskNotificationPermission = .undetermined
    private let log = Logger(subsystem: "com.prismtasks.desktop", category: "notifications")

    init(delivery: any TaskNotificationDelivery, defaults: UserDefaults = .standard,
         now: @escaping () -> Date = { .now }, calendar: @escaping () -> Calendar = { .current }) {
        self.delivery = delivery
        self.defaults = defaults
        self.now = now
        self.calendar = calendar
        entries = defaults.data(forKey: "scheduled-task-notices").flatMap {
            try? JSONDecoder().decode([String: [String: Scheduled]].self, from: $0)
        } ?? [:]
    }

    func refreshPermission(requestIfNeeded: Bool) async -> TaskNotificationPermission {
        if let permissionCheck {
            let result = await permissionCheck.task.value
            if !requestIfNeeded || permissionCheck.requestsAccess || result != .undetermined { return result }
            return await refreshPermission(requestIfNeeded: true)
        }
        let check = Task {
            let result = await delivery.permission(requestIfNeeded: requestIfNeeded)
            permission = result
            permissionCheck = nil
            startWorker()
            return result
        }
        permissionCheck = (requestIfNeeded, check)
        return await check.value
    }

    func update(account: String, snapshot: TaskSnapshot, reminders: [TaskKey: TaskDay]) {
        plans[account] = TaskNotice.plan(account: account, snapshot: snapshot, reminders: reminders,
                                        today: TaskDay(now(), calendar: calendar()))
        updates.insert(account)
        startWorker()
    }

    func remove(account: String) {
        plans[account] = nil
        updates.insert(account)
        startWorker()
    }

    func finishPendingUpdates() async {
        await worker?.value
    }

    private func startWorker() {
        guard worker == nil, !updates.isEmpty else { return }
        worker = Task {
            defer { worker = nil }
            while let account = updates.first(where: { permission == .allowed || plans[$0] == nil }) {
                updates.remove(account)
                await reconcile(account: account, notices: plans[account])
            }
        }
    }

    private func reconcile(account: String, notices: [TaskNotice]?) async {
        let pending = await delivery.pending(for: account)
        let currentDate = now()
        let currentCalendar = calendar()
        let today = TaskDay(currentDate, calendar: currentCalendar)
        let active = (notices ?? []).filter { $0.day >= today }
        let desired = Set(active.map(\.id))
        let stale = pending.keys.filter { !desired.contains($0) }
        if !stale.isEmpty { delivery.cancel(Array(stale)) }

        // Retain already-delivered notices for today so reopening a task or dismissing its notification does not repeat it.
        let previous = entries[account] ?? [:]
        var next = notices == nil ? [:] : previous.filter { _, value in value.day >= today.key && value.fireDate <= currentDate }
        for notice in active {
            guard let morning = notice.morning(calendar: currentCalendar) else { continue }
            let existing = pending[notice.id]
            if existing == nil, next[notice.id] != nil { continue }

            let immediate = morning <= currentDate
            let fireDate = immediate ? currentDate.addingTimeInterval(2) : morning
            if let existing, existing.title == notice.taskTitle,
               (existing.isImmediate && immediate || abs(existing.fireDate.timeIntervalSince(fireDate)) < 1) {
                next[notice.id] = Scheduled(day: notice.day.key, fireDate: previous[notice.id]?.fireDate ?? existing.fireDate)
                continue
            }
            do {
                try await delivery.schedule(notice, for: account, at: fireDate, immediate: immediate, calendar: currentCalendar)
                next[notice.id] = Scheduled(day: notice.day.key, fireDate: fireDate)
            } catch {
                log.error("A task notification could not be scheduled: \(error.localizedDescription, privacy: .private)")
            }
        }
        entries[account] = next.isEmpty ? nil : next
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: "scheduled-task-notices")
        }
    }
}
