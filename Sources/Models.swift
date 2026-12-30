import Foundation

struct GoogleAccount: Codable, Identifiable, Equatable, Sendable {
    let sub: String
    let email: String
    let name: String?
    var id: String { sub }
    var displayName: String { name ?? email }
    var initials: String {
        String(displayName.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first))
            .uppercased()
    }
}

struct TaskList: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var title: String
}

struct GoogleTask: Codable, Identifiable, Equatable, Sendable {
    struct SourceLink: Codable, Equatable, Sendable {
        var description: String?
        var link: String?
    }

    var id: String
    var title: String
    var notes: String? = nil
    var status = "needsAction"
    var due: String? = nil
    var completed: String? = nil
    var parent: String? = nil
    var position: String? = nil
    var hidden: Bool? = nil
    var webViewLink: String? = nil
    var links: [SourceLink]? = nil
    var assignmentInfo: AssignmentInfo? = nil

    struct AssignmentInfo: Codable, Equatable, Sendable {
        var linkToTask: String?
    }

    var isDone: Bool { status == "completed" }
    var isAssigned: Bool { assignmentInfo != nil }
    var dueDay: TaskDay? { due.flatMap(TaskDay.init(googleDate:)) }
}

struct TaskDay: Codable, Hashable, Comparable, Sendable {
    let key: String

    init(_ date: Date, calendar: Calendar = .current) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let dateParts = gregorian.dateComponents([.year, .month, .day], from: date)
        key = String(format: "%04d-%02d-%02d", dateParts.year ?? 0, dateParts.month ?? 0, dateParts.day ?? 0)
    }

    init?(googleDate: String) {
        let prefix = String(googleDate.prefix(10))
        guard prefix.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        key = prefix
        guard let date = date(), TaskDay(date).key == prefix else { return nil }
    }

    var apiValue: String { key + "T00:00:00.000Z" }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.key < rhs.key }

    func date(calendar: Calendar = .current) -> Date? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    var label: String {
        guard let date = date() else { return key }
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

struct TaskKey: Hashable, Codable, Sendable {
    let listID: String
    let taskID: String
}

struct TaskItem: Identifiable {
    let list: TaskList
    let task: GoogleTask
    var depth = 0
    var id: TaskKey { TaskKey(listID: list.id, taskID: task.id) }
}

struct TaskSnapshot: Equatable, Sendable {
    var lists: [TaskList] = []
    var tasks: [String: [GoogleTask]] = [:]

    func items(in list: TaskList) -> [TaskItem] {
        let ordered = (tasks[list.id] ?? []).sorted {
            let lhs = ($0.position ?? "", $0.id)
            let rhs = ($1.position ?? "", $1.id)
            return lhs < rhs
        }
        let visibleIDs = Set(ordered.map(\.id))
        let children = Dictionary(grouping: ordered) { task in
            task.parent.flatMap { visibleIDs.contains($0) ? $0 : nil }
        }
        var result: [TaskItem] = []
        var visited = Set<String>()
        func append(_ task: GoogleTask, depth: Int) {
            guard visited.insert(task.id).inserted else { return }
            result.append(TaskItem(list: list, task: task, depth: depth))
            for child in children[task.id] ?? [] { append(child, depth: depth + 1) }
        }
        for task in children[nil] ?? [] { append(task, depth: 0) }
        for task in ordered { append(task, depth: 0) }
        return result
    }

    func item(_ key: TaskKey) -> TaskItem? {
        guard let list = lists.first(where: { $0.id == key.listID }) else { return nil }
        return items(in: list).first(where: { $0.id == key })
    }

    func descendants(of key: TaskKey) -> Set<String> {
        let children = Dictionary(grouping: tasks[key.listID] ?? [], by: \.parent)
        var result = Set([key.taskID])
        var pending = [key.taskID]
        while let parent = pending.popLast() {
            for task in children[parent] ?? [] where result.insert(task.id).inserted {
                pending.append(task.id)
            }
        }
        result.remove(key.taskID)
        return result
    }

    mutating func put(_ task: GoogleTask, in list: String) {
        if let index = tasks[list]?.firstIndex(where: { $0.id == task.id }) {
            tasks[list]?[index] = task
        } else {
            tasks[list, default: []].append(task)
        }
    }

    mutating func remove(_ key: TaskKey) {
        let ids = descendants(of: key).union([key.taskID])
        tasks[key.listID]?.removeAll { ids.contains($0.id) }
    }
}

struct TaskDraft: Identifiable {
    var id = UUID()
    var key: TaskKey?
    var listID: String
    var parent: String?
    var title = ""
    var notes = ""
    var due: Date?
    var assigned = false

    init(listID: String, parent: String? = nil, title: String = "", due: Date? = nil) {
        self.listID = listID
        self.parent = parent
        self.title = title
        self.due = due
    }

    init(_ item: TaskItem) {
        key = item.id
        listID = item.list.id
        parent = item.task.parent
        title = item.task.title
        notes = item.task.notes ?? ""
        due = item.task.dueDay?.date()
        assigned = item.task.isAssigned
    }

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var valid: Bool { !trimmedTitle.isEmpty && trimmedTitle.utf16.count <= 1024 && notes.utf16.count <= 8192 }
}

enum PrismError: LocalizedError {
    case message(String)
    case http(Int, String)
    case reconnect
    case oauthCancelled

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .http(_, let text): return text
        case .reconnect: return "Google access expired. Choose Reconnect in the account menu."
        case .oauthCancelled: return "Google sign-in was canceled."
        }
    }

    var isUnauthorized: Bool {
        if case .http(401, _) = self { return true }
        return false
    }
}
