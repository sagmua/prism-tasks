import Foundation

enum GoogleTransport {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    static func send(_ request: URLRequest, using session: URLSession = session) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw PrismError.message("Google returned an invalid response.")
        }
        guard (200..<300).contains(response.statusCode) else {
            let parsed = try? JSONDecoder().decode(ErrorReply.self, from: data)
            let detail = parsed?.error.message ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            throw PrismError.http(response.statusCode, "Google: \(detail)")
        }
        return data
    }

    private struct ErrorReply: Decodable {
        let error: Detail
        struct Detail: Decodable { let message: String }
    }
}

struct GoogleTasksAPI: Sendable {
    let accessToken: String
    var session: URLSession = GoogleTransport.session
    private let base = "https://tasks.googleapis.com/tasks/v1"
    private let listPath = "/users/@me/lists"

    private struct Page<Item: Decodable>: Decodable {
        let items: [Item]?
        let nextPageToken: String?
    }

    func lists() async throws -> [TaskList] {
        try await allPages(TaskList.self, path: listPath, query: ["maxResults": "100"])
    }

    func tasks(listID: String) async throws -> [GoogleTask] {
        try await allPages(GoogleTask.self, path: tasksPath(listID), query: [
            "maxResults": "100", "showCompleted": "true", "showHidden": "true", "showAssigned": "true"
        ])
    }

    func snapshot() async throws -> TaskSnapshot {
        let lists = try await lists()
        let tasksByList = try await withThrowingTaskGroup(of: (String, [GoogleTask]).self) { group in
            var remaining = lists.makeIterator()
            for _ in 0..<4 {
                guard let list = remaining.next() else { break }
                group.addTask { (list.id, try await tasks(listID: list.id)) }
            }
            var result: [String: [GoogleTask]] = [:]
            for try await (id, items) in group {
                result[id] = items
                if let list = remaining.next() {
                    group.addTask { (list.id, try await tasks(listID: list.id)) }
                }
            }
            return result
        }
        return TaskSnapshot(lists: lists, tasks: tasksByList)
    }

    func save(_ draft: TaskDraft, original: GoogleTask? = nil) async throws -> GoogleTask {
        var body: [String: Any] = [:]
        let due = draft.due.map { TaskDay($0) }
        if draft.trimmedTitle != original?.title { body["title"] = draft.trimmedTitle }
        if !draft.assigned, draft.notes != (original?.notes ?? "") { body["notes"] = draft.notes }
        if due != original?.dueDay {
            body["due"] = (due?.apiValue as Any?) ?? NSNull()
        }
        if let key = draft.key {
            if body.isEmpty, let original { return original }
            return try await object(GoogleTask.self, taskPath(key), method: "PATCH", body: body)
        }
        let query = draft.parent.map { ["parent": $0] } ?? [:]
        return try await object(GoogleTask.self, tasksPath(draft.listID), method: "POST", query: query, body: body)
    }

    func complete(_ key: TaskKey, done: Bool) async throws -> GoogleTask {
        let body: [String: Any] = done ? ["status": "completed"] : ["status": "needsAction", "completed": NSNull()]
        return try await object(GoogleTask.self, taskPath(key), method: "PATCH", body: body)
    }

    func schedule(_ key: TaskKey, day: TaskDay) async throws -> GoogleTask {
        try await object(GoogleTask.self, taskPath(key), method: "PATCH", body: ["due": day.apiValue])
    }

    func move(_ key: TaskKey, destination: String, parent: String?, previous: String?) async throws -> GoogleTask {
        var query: [String: String] = [:]
        if destination != key.listID { query["destinationTasklist"] = destination }
        query["parent"] = parent
        query["previous"] = previous
        return try await object(GoogleTask.self, taskPath(key) + "/move", method: "POST", query: query)
    }

    func delete(_ key: TaskKey) async throws {
        _ = try await send(taskPath(key), method: "DELETE")
    }

    func saveList(title: String, id: String?) async throws -> TaskList {
        let path = id.map { listPath + "/" + segment($0) } ?? listPath
        return try await object(TaskList.self, path, method: id == nil ? "POST" : "PATCH", body: ["title": title])
    }

    func deleteList(id: String) async throws {
        _ = try await send(listPath + "/" + segment(id), method: "DELETE")
    }

    private func allPages<Item: Decodable>(_ type: Item.Type, path: String, query: [String: String]) async throws -> [Item] {
        var result: [Item] = []
        var cursor: String?
        var visited = Set<String>()
        repeat {
            var parameters = query
            parameters["pageToken"] = cursor
            let page = try await object(Page<Item>.self, path, query: parameters)
            result += page.items ?? []
            cursor = page.nextPageToken
            if let cursor, !visited.insert(cursor).inserted {
                throw PrismError.message("Google returned a repeated page token.")
            }
        } while cursor != nil
        return result
    }

    private func object<T: Decodable>(
        _ type: T.Type, _ path: String, method: String = "GET", query: [String: String] = [:], body: [String: Any]? = nil
    ) async throws -> T {
        let bytes = try await send(path, method: method, query: query, body: body)
        return try JSONDecoder().decode(type, from: bytes)
    }

    private func send(
        _ path: String, method: String, query: [String: String] = [:], body: [String: Any]? = nil
    ) async throws -> Data {
        var components = URLComponents(string: base + path)!
        if !query.isEmpty {
            components.queryItems = query.sorted(by: { $0.key < $1.key }).map { .init(name: $0.key, value: $0.value) }
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await GoogleTransport.send(request, using: session)
    }

    private func tasksPath(_ listID: String) -> String { "/lists/" + segment(listID) + "/tasks" }
    private func taskPath(_ key: TaskKey) -> String { tasksPath(key.listID) + "/" + segment(key.taskID) }
    private func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_~"
        )) ?? ""
    }
}
