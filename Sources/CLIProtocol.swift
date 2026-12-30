import Foundation

enum PrismCommand: String, Codable, Sendable {
    case accounts, sync
    case lists, createList, renameList, deleteList
    case tasks, getTask, createTask, editTask, completeTask, reopenTask, moveTask, deleteTask
}

struct PrismRequest: Codable, Sendable {
    var version = 1
    let command: PrismCommand
    var account: String?
    var demo = false
    var list: String?
    var task: String?
    var title: String?
    var notes: String?
    var due: String?
    var clearDue = false
    var parent: String?
    var destination: String?
    var after: String?
    var query: String?
    var status: String?
    var limit: Int?
    var offset: Int?
    var confirmed = false
}

struct PrismCLITask: Codable, Sendable {
    let id: String
    let listID: String
    let listTitle: String
    let title: String
    let notes: String?
    let status: String
    let due: String?
    let completedAt: String?
    let parentID: String?
    let assigned: Bool

    init(_ item: TaskItem) {
        id = item.task.id
        listID = item.list.id
        listTitle = item.list.title
        title = item.task.title
        notes = item.task.notes
        status = item.task.isDone ? "completed" : "open"
        due = item.task.dueDay?.key
        completedAt = item.task.completed
        parentID = item.task.parent
        assigned = item.task.isAssigned
    }

    private enum CodingKeys: String, CodingKey {
        case id, listID, listTitle, title, notes, status, due, completedAt, parentID, assigned
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(listID, forKey: .listID)
        try c.encode(listTitle, forKey: .listTitle)
        try c.encode(title, forKey: .title)
        try c.encode(notes, forKey: .notes)
        try c.encode(status, forKey: .status)
        try c.encode(due, forKey: .due)
        try c.encode(completedAt, forKey: .completedAt)
        try c.encode(parentID, forKey: .parentID)
        try c.encode(assigned, forKey: .assigned)
    }
}

struct PrismCLIAccount: Codable, Sendable {
    let email: String
    let name: String
    let selected: Bool
    let needsReconnect: Bool
}

struct PrismResult: Codable, Sendable {
    var account: String?
    var accounts: [PrismCLIAccount]?
    var lists: [TaskList]?
    var list: TaskList?
    var tasks: [PrismCLITask]?
    var task: PrismCLITask?
    var matchedCount: Int?
    var offset: Int?
    var nextOffset: Int?
    var deletedID: String?
    var listCount: Int?
    var taskCount: Int?
}

struct PrismCLIError: LocalizedError, Codable, Sendable {
    let code: String
    let message: String
    var errorDescription: String? { message }
}

struct PrismResponse: Codable, Sendable {
    let ok: Bool
    let result: PrismResult?
    let error: PrismCLIError?

    init(_ result: PrismResult) {
        ok = true
        self.result = result
        error = nil
    }

    init(_ error: PrismCLIError) {
        ok = false
        result = nil
        self.error = error
    }
}
