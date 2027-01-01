import Foundation

private struct CheckFailure: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw CheckFailure(message) }
}

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "tasks.googleapis.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let (status, json) = try fixture(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                           httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if let json { client?.urlProtocol(self, didLoad: Data(json.utf8)) }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func fixture(_ request: URLRequest) throws -> (Int, String?) {
        try require(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token", "Missing bearer header")
        let path = request.url!.path()
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let parameters = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        switch (request.httpMethod, path) {
        case ("GET", "/tasks/v1/users/@me/lists"):
            switch parameters["pageToken"] {
            case nil: return (200, #"{"items":[{"id":"sample","title":"Sample"}],"nextPageToken":"a+/="}"#)
            case "a+/=": return (200, #"{"items":[{"id":"empty","title":"Empty"}]}"#)
            default: throw CheckFailure("List page token was altered")
            }
        case ("GET", "/tasks/v1/lists/sample/tasks"):
            try require(parameters["showCompleted"] == "true" && parameters["showHidden"] == "true"
                        && parameters["showAssigned"] == "true", "The task query omits completed, hidden, or assigned tasks")
            if parameters["pageToken"] == nil {
                return (200, #"{"items":[{"id":"parent","title":"Parent","status":"needsAction","position":"1","due":"2026-12-10T00:00:00.000Z"}],"nextPageToken":"p2"}"#)
            }
            try require(parameters["pageToken"] == "p2", "Task page token was altered")
            return (200, #"{"items":[{"id":"child","title":"Child","status":"completed","hidden":true,"parent":"parent","position":"1"}]}"#)
        case ("GET", "/tasks/v1/lists/empty/tasks"):
            return (200, #"{"kind":"tasks#tasks"}"#)
        case ("POST", "/tasks/v1/lists/sample/tasks"):
            let body = try requestBody(request)
            try require(parameters["parent"] == "parent", "New subtask needs a parent parameter")
            try require(body["title"] as? String == "New child" && body["due"] as? String == "2026-12-10T00:00:00.000Z",
                        "Task creation must send a trimmed title and UTC date-only due date")
            return (200, #"{"id":"new","title":"New child","status":"needsAction","parent":"parent"}"#)
        case ("PATCH", "/tasks/v1/lists/sample/tasks/parent"):
            let body = try requestBody(request)
            if body["title"] != nil {
                try require(body.count == 1, "Editing a title must preserve existing Google-only task fields")
                return (200, #"{"id":"parent","title":"Renamed","status":"needsAction"}"#)
            }
            if body["due"] != nil {
                try require(body["due"] is NSNull, "Clearing a due date must explicitly send null")
                return (200, #"{"id":"parent","title":"Parent","status":"needsAction"}"#)
            }
            if body["status"] as? String == "completed" {
                return (200, #"{"id":"parent","title":"Parent","status":"completed"}"#)
            }
            try require(body["status"] as? String == "needsAction" && body["completed"] is NSNull,
                        "Reopen must clear the completion timestamp")
            return (200, #"{"id":"parent","title":"Parent","status":"needsAction"}"#)
        case ("POST", "/tasks/v1/lists/sample/tasks/parent/move"):
            try require(parameters["destinationTasklist"] == "empty" && parameters["parent"] == nil,
                        "Cross-list move must set the destination list and omit parent for a top-level task")
            return (200, #"{"id":"parent","title":"Parent","status":"needsAction"}"#)
        case ("DELETE", "/tasks/v1/lists/sample/tasks/parent"):
            return (204, nil)
        case ("POST", "/tasks/v1/users/@me/lists"):
            let body = try requestBody(request)
            try require(body["title"] as? String == "New list", "List creation must send title")
            return (200, #"{"id":"new-list","title":"New list"}"#)
        case ("PATCH", "/tasks/v1/users/@me/lists/new-list"):
            let body = try requestBody(request)
            try require(body["title"] as? String == "Renamed list", "List rename must send title")
            return (200, #"{"id":"new-list","title":"Renamed list"}"#)
        case ("DELETE", "/tasks/v1/users/@me/lists/new-list"):
            return (204, nil)
        default:
            throw CheckFailure("Unexpected API request: \(request.httpMethod ?? "") \(path)")
        }
    }

    private func requestBody(_ request: URLRequest) throws -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                guard read > 0 else { break }
                data.append(contentsOf: buffer.prefix(read))
            }
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CheckFailure("Missing JSON request body")
        }
        return json
    }
}

@MainActor
private final class FakeTaskNotificationDelivery: TaskNotificationDelivery {
    var status: TaskNotificationPermission = .allowed
    var requests: [String: [String: PendingTaskNotice]] = [:]
    var scheduled: [(TaskNotice, Date, Bool)] = []
    var cancellations: [String] = []

    func permission(requestIfNeeded: Bool) async -> TaskNotificationPermission { status }
    func pending(for account: String) async -> [String: PendingTaskNotice] { requests[account] ?? [:] }

    func schedule(_ notice: TaskNotice, for account: String, at date: Date, immediate: Bool, calendar: Calendar) async throws {
        scheduled.append((notice, date, immediate))
        requests[account, default: [:]][notice.id] = PendingTaskNotice(
            title: notice.taskTitle, fireDate: date, isImmediate: immediate
        )
    }

    func cancel(_ identifiers: [String]) {
        cancellations += identifiers
        for account in Array(requests.keys) {
            for id in identifiers { requests[account]?[id] = nil }
        }
    }
}

@main
struct Checks {
    @MainActor static func main() async {
        do {
            try testDates()
            try testWelcome()
            print("Passed first-launch Keychain gating and relaunch.")
            try testReleaseOAuth()
            try await testDemo()
            try await testNotifications()
            print("Passed notification scheduling, deduplication, and cancellation.")
            try await testAPI()
            print("Passed dates, demo workflows, and Google Tasks REST fixtures.")
            try await testLoopback()
            print("Passed OAuth loopback callback.")
            try await testCLI()
            print("Passed local CLI argument parsing, socket transport, account selection, and task/list lifecycle.")
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }

    static func testDates() throws {
        for zone in ["America/Los_Angeles", "Europe/Madrid", "Pacific/Auckland"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            let day = TaskDay(googleDate: "2026-12-10T00:00:00.000Z")!
            try require(TaskDay(day.date(calendar: calendar)!, calendar: calendar) == day,
                        "Google date moved a day in \(zone)")
        }
        try require(TaskDay(googleDate: "2026-02-31T00:00:00Z") == nil, "Impossible dates must be rejected")
        let client = try DesktopClient.parse(Data(#"{"installed":{"client_id":"test.apps.googleusercontent.com","client_secret":"fixture"}}"#.utf8))
        try require(client.clientID == "test.apps.googleusercontent.com", "Desktop client JSON was not decoded")
        try require((try? DesktopClient.parse(Data(#"{"web":{"client_id":"test.apps.googleusercontent.com"}}"#.utf8))) == nil,
                    "Web OAuth clients must be rejected")
    }

    @MainActor static func testWelcome() throws {
        let suite = "PrismWelcomeChecks-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = GoogleAccount(sub: "test", email: "test@example.com", name: nil)
        let other = GoogleAccount(sub: "other", email: "other@example.com", name: nil)
        defaults.set(try JSONEncoder().encode([other, account]), forKey: "accounts")
        defaults.set(account.id, forKey: "active-account")
        let client = DesktopClient(clientID: "test.apps.googleusercontent.com", secret: nil)
        var reads: [String] = []
        var denied = true
        let loadClient: () -> DesktopClient? = {
            reads.append("client")
            return nil
        }
        let loadTokens: (String) throws -> GoogleTokens? = { id in
            reads.append(id)
            if denied { throw PrismError.message("Access denied") }
            return GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
                                expiry: Date().addingTimeInterval(3600), clientID: client.clientID)
        }
        func launch() -> TaskStore {
            TaskStore(defaults: defaults, loadClient: loadClient, loadTokens: loadTokens, loadReleaseClient: { client })
        }

        let first = launch()
        first.start()
        try require(!first.isReady && first.account == nil && reads.isEmpty, "Startup must wait for Continue")
        let reopened = launch()
        try require(!reopened.isReady && reads.isEmpty, "Closing the welcome must not count as continuing")
        reopened.continueFromWelcome()
        try require(!reopened.isReady && reopened.account == nil && reopened.keychainAccessFailed,
                    "Denied token access must leave the welcome visible with a retry")
        try require(reads == ["client", account.id], "Only the active account token should be requested")
        let afterDenial = launch()
        try require(!afterDenial.isReady && reads.count == 2, "Denied access must not complete onboarding")
        denied = false
        reads.removeAll()
        let observer = reopened.$isReady.sink { ready in
            if ready { reads.append("ready") }
        }
        reopened.continueFromWelcome()
        reopened.continueFromWelcome()
        observer.cancel()
        try require(reopened.isReady && !reopened.keychainAccessFailed && reopened.account?.id == account.id
                    && reads == ["client", account.id, "ready"],
                    "Continue must read the active token once before showing the workspace")
        let next = launch()
        try require(next.isReady && reads.count == 5, "Subsequent launches should go directly to the workspace")
        let missing = TaskStore(defaults: defaults, loadClient: { client }, loadTokens: { _ in nil })
        try require(missing.isReady && missing.needsReconnect, "Missing tokens must offer Google reconnection")
        let damaged = TaskStore(defaults: defaults, loadClient: { client }, loadTokens: { _ in
            try JSONDecoder().decode(GoogleTokens.self, from: Data())
        })
        try require(damaged.isReady && damaged.needsReconnect, "Damaged tokens must offer Google reconnection")
    }

    @MainActor static func testReleaseOAuth() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bundleURL = directory.appendingPathComponent("PrismOAuthTest.bundle")
        let contents = bundleURL.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let input = directory.appendingPathComponent("client.json")
        let config = #"{"installed":{"client_id":"test.apps.googleusercontent.com","client_secret":"fixture","project_id":"development-fixture"}}"#
        try Data(config.utf8).write(to: input)
        let client = try DesktopClient.read(from: input)
        let packaged = resources.appendingPathComponent("PrismReleaseOAuth.json")
        try client.writeBundledConfiguration(to: packaged)
        let packagedText = try String(contentsOf: packaged, encoding: .utf8)
        try require(!packagedText.contains("project_id"), "Release configuration must omit unneeded metadata")

        let info = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "com.prismtasks.oauth-test",
            "CFBundlePackageType": "BNDL"
        ], format: .xml, options: 0)
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        guard let bundle = Bundle(url: bundleURL) else { throw CheckFailure("Could not load OAuth test bundle") }
        let bundled = try DesktopClient.bundled(in: bundle)
        try require(bundled?.clientID == client.clientID && bundled?.secret == client.secret, "Bundled Desktop client must round-trip")

        let defaults = UserDefaults(suiteName: "PrismOAuthChecks-" + UUID().uuidString)!
        let source = TaskStore(defaults: defaults, loadClient: { nil }, loadReleaseClient: { nil })
        source.continueFromWelcome()
        try require(!source.hasConfiguration && !source.usesReleaseClient, "A fresh source build must require client setup")
        let manual = TaskStore(defaults: defaults, loadClient: { client }, loadReleaseClient: { nil })
        try require(manual.hasConfiguration && !manual.usesReleaseClient, "Source builds must still recognize a personal client")
        let release = TaskStore(defaults: defaults, loadClient: { nil }, loadReleaseClient: { try DesktopClient.bundled(in: bundle) })
        try require(release.hasConfiguration && release.usesReleaseClient, "A fresh release must load sign-in without a personal client")
    }

    @MainActor static func testNotifications() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        let today = TaskDay(googleDate: "2026-12-12")!
        let tomorrow = TaskDay(googleDate: "2026-12-13")!
        let yesterday = TaskDay(googleDate: "2026-12-11")!
        var now = today.date(calendar: calendar)!
        let list = TaskList(id: "inbox", title: "Inbox")
        let current = GoogleTask(id: "now", title: "Due today", due: today.apiValue)
        let future = GoogleTask(id: "later", title: "Due tomorrow", due: tomorrow.apiValue)
        let done = GoogleTask(id: "done", title: "Completed", status: "completed", due: today.apiValue)
        let overdue = GoogleTask(id: "past", title: "Overdue", due: yesterday.apiValue)
        let withoutDue = GoogleTask(id: "undated", title: "Extra reminder only")
        var state = TaskSnapshot(lists: [list], tasks: [list.id: [current, future, done, overdue, withoutDue]])
        let nowKey = TaskKey(listID: list.id, taskID: current.id)
        let futureKey = TaskKey(listID: list.id, taskID: future.id)
        let doneKey = TaskKey(listID: list.id, taskID: done.id)
        let undatedKey = TaskKey(listID: list.id, taskID: withoutDue.id)
        let dates = [nowKey: tomorrow, futureKey: yesterday, doneKey: tomorrow, undatedKey: tomorrow]

        do {
            try TaskReminderChange.set(yesterday).validate(today: today)
            throw CheckFailure("Past reminder dates must be rejected")
        } catch is PrismError {
            // Expected.
        }
        try TaskReminderChange.set(today).validate(today: today)
        try TaskReminderChange.set(tomorrow).validate(today: today)

        let defaults = UserDefaults(suiteName: "PrismNoticeChecks-" + UUID().uuidString)!
        let delivery = FakeTaskNotificationDelivery()
        delivery.status = .denied
        var scheduler = TaskNotifications(delivery: delivery, defaults: defaults, now: { now }, calendar: { calendar })
        _ = await scheduler.refreshPermission(requestIfNeeded: false)
        scheduler.update(account: "first", snapshot: state, reminders: dates)
        await scheduler.finishPendingUpdates()
        try require(delivery.scheduled.isEmpty, "Denied permission must prevent notifications")

        delivery.status = .allowed
        _ = await scheduler.refreshPermission(requestIfNeeded: true)
        await scheduler.finishPendingUpdates()
        try require(delivery.scheduled.count == 4, "Expected two due notices and two extras for open tasks")
        let catchUp = delivery.scheduled.filter { $0.2 }
        try require(catchUp.count == 1 && catchUp[0].0.kind == .due && catchUp[0].0.day == today,
                    "An open task due today after 9 AM must get one immediate notification")
        try require(delivery.scheduled.filter { !$0.2 }.allSatisfy {
            $0.0.day == tomorrow && calendar.component(.hour, from: $0.1) == 9
        }, "Future notices must be scheduled for 9 AM local time")
        try require(delivery.scheduled.contains { $0.0.kind == .reminder && $0.0.taskTitle == withoutDue.title },
                    "A task can have a reminder without a due date")

        scheduler.update(account: "first", snapshot: state, reminders: dates)
        await scheduler.finishPendingUpdates()
        try require(delivery.scheduled.count == 4, "Sync must not duplicate pending notices")

        let firedID = catchUp[0].0.id
        delivery.requests["first"]?[firedID] = nil
        now.addTimeInterval(60)
        scheduler = TaskNotifications(delivery: delivery, defaults: defaults, now: { now }, calendar: { calendar })
        _ = await scheduler.refreshPermission(requestIfNeeded: false)
        scheduler.update(account: "first", snapshot: state, reminders: dates)
        await scheduler.finishPendingUpdates()
        try require(delivery.scheduled.count == 4, "A notice must not repeat after delivery and app restart")

        scheduler.update(account: "other", snapshot: state, reminders: [:])
        await scheduler.finishPendingUpdates()
        let otherIDs = Set((delivery.requests["other"] ?? [:]).keys)
        try require(otherIDs.count == 2, "A second account must have independent notifications")
        let futureID = try requireNoticeID(delivery.scheduled.map(\.0), title: future.title, kind: .due)
        let undatedID = try requireNoticeID(delivery.scheduled.map(\.0), title: withoutDue.title, kind: .reminder)
        state.tasks[list.id]?[1].status = "completed"
        scheduler.update(account: "first", snapshot: state, reminders: [nowKey: tomorrow])
        await scheduler.finishPendingUpdates()
        try require(delivery.cancellations.contains(futureID) && delivery.cancellations.contains(undatedID),
                    "Completing a task or clearing a reminder must cancel its pending alert")
        try require(Set((delivery.requests["other"] ?? [:]).keys) == otherIDs, "Cancellation must be scoped to its account")

        state.tasks[list.id]?[0].title = "Renamed"
        scheduler.update(account: "first", snapshot: state, reminders: [nowKey: tomorrow])
        await scheduler.finishPendingUpdates()
        try require(delivery.requests["first"]?.values.first?.title == "Renamed", "An edited task must update a pending notification")
        scheduler.remove(account: "first")
        await scheduler.finishPendingUpdates()
        try require(delivery.requests["first"]?.isEmpty == true, "Removing an account must cancel its notifications")
    }

    static func requireNoticeID(_ notices: [TaskNotice], title: String, kind: TaskNotice.Kind) throws -> String {
        guard let notice = notices.first(where: { $0.taskTitle == title && $0.kind == kind }) else {
            throw CheckFailure("Expected notification for \(title)")
        }
        return notice.id
    }

    @MainActor static func testDemo() async throws {
        let store = TaskStore(defaults: UserDefaults(suiteName: "PrismChecks-" + UUID().uuidString)!, loadClient: { nil })
        store.continueFromWelcome()
        store.useDemo()
        let sample = store.snapshot.items(in: store.lists[0])
        try require(store.isDemo && sample.contains { $0.depth == 1 }, "Demo needs nested tasks")
        let list = await store.saveList(title: "Checks", id: nil)
        try require(list != nil, "List creation failed")
        let renamed = await store.saveList(title: "Verification", id: list?.id)
        try require(renamed?.title == "Verification", "List rename failed")
        let id = renamed!.id
        let tomorrow = TaskDay(Calendar.current.date(byAdding: .day, value: 1, to: .now)!)
        let yesterday = TaskDay(Calendar.current.date(byAdding: .day, value: -1, to: .now)!)
        let rejected = await store.save(TaskDraft(listID: id, title: "Invalid reminder"), reminder: .set(yesterday))
        try require(!rejected && store.snapshot.items(in: renamed!).isEmpty,
                    "Saving a past reminder must not create the task")
        let made = await store.save(TaskDraft(listID: id, title: "Test task"), reminder: .set(tomorrow))
        try require(made, "Task creation failed")
        let item = store.snapshot.items(in: renamed!).first!
        try require(store.reminderDate(for: item.id).map { TaskDay($0) } == tomorrow,
                    "Task creation must retain the extra reminder date")
        let subtask = await store.save(TaskDraft(listID: id, parent: item.task.id, title: "Subtask"))
        try require(subtask && store.snapshot.items(in: renamed!).last?.depth == 1, "Subtask creation failed")
        var edit = TaskDraft(item)
        edit.notes = "Editable notes"
        edit.due = .now
        let updated = await store.save(edit)
        try require(updated && store.snapshot.item(item.id)?.task.notes == edit.notes, "Editing did not persist notes")
        try require(store.reminderDate(for: item.id).map { TaskDay($0) } == tomorrow,
                    "Editing a due date must preserve the separate reminder date")
        await store.toggle(item.id)
        try require(store.snapshot.item(item.id)?.task.isDone == true, "Completing task failed")
        await store.toggle(item.id)
        try require(store.snapshot.item(item.id)?.task.isDone == false, "Reopening task failed")
        let destination = store.lists[0].id
        await store.move(item.id, to: destination)
        let moved = TaskKey(listID: destination, taskID: item.task.id)
        try require(store.snapshot.item(item.id) == nil && store.snapshot.descendants(of: moved).count == 1, "Move must retain descendants")
        try require(store.reminderDate(for: moved).map { TaskDay($0) } == tomorrow && store.reminderDate(for: item.id) == nil,
                    "Moving a task must move the reminder to its new list")
        await store.delete(moved)
        try require(store.snapshot.item(moved) == nil && store.snapshot.descendants(of: moved).isEmpty, "Deletion failed")
        try require(store.reminderDate(for: moved) == nil, "Deleting a task must remove its stored reminder")
        await store.deleteList(id)
        try require(!store.lists.contains { $0.id == id }, "List deletion failed")
        store.leaveDemo()
        try require(store.account == nil && store.snapshot.lists.isEmpty, "Demo data leaked across accounts")
    }

    static func testAPI() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        let api = GoogleTasksAPI(accessToken: "fixture-token", session: URLSession(configuration: configuration))
        let workspace = try await api.snapshot()
        try require(workspace.lists.map(\.id) == ["sample", "empty"], "List pagination was incomplete")
        let items = workspace.items(in: workspace.lists[0])
        try require(items.count == 2 && items[1].depth == 1 && items[1].task.isDone, "Task pagination lost hierarchy or completion")
        let day = TaskDay(googleDate: "2026-12-10T00:00:00.000Z")!
        let created = try await api.save(TaskDraft(listID: "sample", parent: "parent", title: "  New child  ", due: day.date()))
        try require(created.parent == "parent", "Subtask response was not decoded")
        var edit = TaskDraft(items[0])
        edit.title = "Renamed"
        let renamed = try await api.save(edit, original: items[0].task)
        try require(renamed.title == "Renamed", "Edited task title missing")
        edit.title = items[0].task.title
        edit.due = nil
        _ = try await api.save(edit, original: items[0].task)
        let completed = try await api.complete(items[0].id, done: true)
        try require(completed.isDone, "Completion response was not decoded")
        let reopened = try await api.complete(items[0].id, done: false)
        try require(!reopened.isDone, "Reopened response was not decoded")
        _ = try await api.move(items[0].id, destination: "empty", parent: nil, previous: nil)
        try await api.delete(items[0].id)
        let list = try await api.saveList(title: "New list", id: nil)
        _ = try await api.saveList(title: "Renamed list", id: list.id)
        try await api.deleteList(id: list.id)
    }

    @MainActor static func testCLI() async throws {
        let suite = "PrismCLIChecks-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let accounts = [
            GoogleAccount(sub: "test-a", email: "alpha@example.com", name: nil),
            GoogleAccount(sub: "test-b", email: "beta@example.com", name: nil)
        ]
        defaults.set(try JSONEncoder().encode(accounts), forKey: "accounts")
        let store = TaskStore(defaults: defaults, loadClient: { nil }, loadTokens: { _ in nil })
        store.continueFromWelcome()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pcli-" + UUID().uuidString.prefix(10))
        let endpoint = directory.appendingPathComponent("control.sock")
        let server = try PrismSocketServer(endpoint: endpoint) { await store.respondToCLI($0) }
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }

        func call(_ arguments: [String]) async throws -> PrismResponse {
            guard case .run(let request) = try PrismArguments.parse(arguments) else {
                throw CheckFailure("Expected CLI command")
            }
            return try await Task.detached {
                let socket = try CLISocket.connect(to: endpoint)
                defer { close(socket) }
                return try CLISocket.exchange(request, over: socket)
            }.value
        }

        let duplicate = try? PrismSocketServer(endpoint: endpoint) { await store.respondToCLI($0) }
        try require(duplicate == nil, "A second listener could overwrite a running Prism socket")
        let connected = try await call(["accounts"])
        try require(connected.result?.accounts?.count == 2, "CLI accounts did not list both signed-in profiles")
        let ambiguous = try await call(["lists"])
        try require(ambiguous.error?.code == "account_required", "CLI silently selected an account among multiple Google profiles")
        let wrongAccount = try await call(["--account", "wrong@example.com", "lists"])
        try require(wrongAccount.error?.code == "account_not_found", "CLI accepted an unrecognized account")
        let lists = try await call(["--demo", "lists"])
        try require(lists.result?.lists?.count == 3, "CLI failed to list demo task lists")
        let list = try await call(["--demo", "lists", "create", "--title", "CLI checks"])
        guard let listID = list.result?.list?.id else { throw CheckFailure(list.error?.message ?? "No created list") }
        let renamedList = try await call(["--demo", "lists", "rename", "--list", listID, "--title", "CLI checks renamed"])
        try require(renamedList.result?.list?.title == "CLI checks renamed", "CLI list rename failed")
        let invalid = try await call(["--demo", "tasks", "create", "--list", listID, "--title", "Test", "--due", "2026-02-31"])
        try require(invalid.error?.code == "invalid_date", "CLI accepted an invalid due date")
        let create = try await call(["--demo", "tasks", "create", "--list", listID, "--title", "Due via CLI",
                                     "--notes=--literal", "--due", "2027-01-15"])
        guard let task = create.result?.task else { throw CheckFailure(create.error?.message ?? "No created task") }
        try require(task.due == "2027-01-15" && task.notes == "--literal", "CLI altered due date or notes")
        let key = ["--list", listID, "--task", task.id]
        let listed = try await call(["--demo", "tasks", "list", "--list", listID, "--query", "due cli",
                                     "--due", "2027-01-15", "--limit", "1"])
        try require(listed.result?.tasks?.first?.id == task.id && listed.result?.matchedCount == 1, "CLI filtered lookup failed")
        let subtask = try await call(["--demo", "tasks", "create", "--list", listID, "--title", "Child", "--parent", task.id])
        try require(subtask.result?.task?.parentID == task.id, "CLI failed to create a subtask")
        let edit = try await call(["--demo", "tasks", "edit", "--clear-due", "--notes", ""] + key)
        try require(edit.ok && edit.result?.task?.due == nil && edit.result?.task?.notes == "", "CLI did not clear due date or notes")
        let complete = try await call(["--demo", "tasks", "complete"] + key)
        try require(complete.result?.task?.status == "completed", "CLI did not complete task")
        let reopen = try await call(["--demo", "tasks", "reopen"] + key)
        try require(reopen.result?.task?.status == "open", "CLI did not reopen task")
        let move = try await call(["--demo", "tasks", "move", "--to", "Studio"] + key)
        try require(move.result?.task?.listID == "studio", "CLI did not move task to destination list")
        let get = try await call(["--demo", "tasks", "get", "--list", "studio", "--task", task.id])
        try require(get.result?.task?.id == task.id, "CLI get did not find the moved task")
        let unconfirmed = try await call(["--demo", "tasks", "delete", "--list", "studio", "--task", task.id])
        try require(unconfirmed.error?.code == "confirmation_required", "CLI accepted unconfirmed deletion")
        let removed = try await call(["--demo", "tasks", "delete", "--list", "studio", "--task", task.id, "--yes"])
        try require(removed.result?.deletedID == task.id, "CLI did not delete task")
        let removedList = try await call(["--demo", "lists", "delete", "--list", listID, "--yes"])
        try require(removedList.result?.deletedID == listID, "CLI did not delete list")
        try require(store.selectedID == "test-a", "CLI changed the selected app account")
    }

    static func testLoopback() async throws {
        let listener = try Loopback(state: "expected-state")
        defer { listener.stop() }
        let port = try await listener.port()
        let base = "http://127.0.0.1:\(port)/oauth/callback"
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config)
        let (_, wrong) = try await session.data(from: URL(string: base + "?state=wrong&code=incorrect")!)
        try require((wrong as? HTTPURLResponse)?.statusCode == 404, "Callback accepted a mismatched OAuth state")
        let (_, correct) = try await session.data(from: URL(string: base + "?state=expected-state&code=a%2Bb%2Fc")!)
        try require((correct as? HTTPURLResponse)?.statusCode == 200, "Callback rejected the matching OAuth state")
        let code = try await listener.code()
        try require(code == "a+b/c", "OAuth callback corrupted the authorization code")
    }
}
