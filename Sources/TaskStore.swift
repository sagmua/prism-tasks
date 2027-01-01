import AppKit
import Combine
import Foundation

@MainActor
final class TaskStore: ObservableObject {
    static let demo = GoogleAccount(sub: "demo", email: "Local demo", name: "Sample workspace")

    @Published private(set) var isReady = false
    @Published private(set) var keychainAccessFailed = false
    @Published private(set) var accounts: [GoogleAccount] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var snapshot = TaskSnapshot()
    @Published private(set) var hasConfiguration = false
    @Published private(set) var signingIn = false
    @Published private(set) var syncing = false
    @Published private(set) var saving = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var needsReconnect = false
    @Published var error: String?
    @Published var presentSetup = false
    @Published private(set) var cliIssue: String?
    @Published private(set) var notificationPermission: TaskNotificationPermission = .undetermined
    @Published private var reminders: [String: [TaskKey: TaskDay]] = [:]

    private struct Workspace {
        var snapshot: TaskSnapshot
        var fetchedAt: Date?
    }

    private var workspaces: [String: Workspace] = [:]
    private var access: [String: GoogleTokens] = [:]
    private var refreshes: [String: Task<GoogleTasksAPI, Error>] = [:]
    private var personalClient: DesktopClient?
    private var releaseClient: DesktopClient?
    private var workspaceLoads: [String: Task<TaskSnapshot, Error>] = [:]
    private var expired = Set<String>()
    private var revision: [String: Int] = [:]
    private var signInTask: Task<Void, Never>?
    private var refreshLoop: Task<Void, Never>?
    private static let welcomeKey = "keychain-welcome-completed"
    private let loadTokens: (String) throws -> GoogleTokens?
    private let loadClient: () throws -> DesktopClient?
    private let defaults: UserDefaults
    private let notifications: TaskNotifications?
    private var requestedNotificationPermission = false
    private var cliServer: PrismSocketServer?

    init(
        defaults: UserDefaults = .standard,
        notifications: TaskNotifications? = nil,
        loadClient: @escaping () throws -> DesktopClient? = { try Vault.read(DesktopClient.self, key: Vault.configurationKey) },
        loadTokens: @escaping (String) throws -> GoogleTokens? = { try Vault.read(GoogleTokens.self, key: Vault.tokenKey($0)) },
        loadReleaseClient: () throws -> DesktopClient? = { try DesktopClient.bundled() }
    ) {
        self.defaults = defaults
        self.notifications = notifications
        if let stored = defaults.data(forKey: "task-reminder-dates"),
           let saved = try? JSONDecoder().decode([String: [TaskKey: TaskDay]].self, from: stored) {
            reminders = saved
        }
        self.loadClient = loadClient
        self.loadTokens = loadTokens
        do {
            releaseClient = try loadReleaseClient()
        } catch {
            self.error = error.localizedDescription
        }
        if defaults.bool(forKey: Self.welcomeKey) {
            openWorkspace()
        }
    }

    func continueFromWelcome() {
        guard !isReady else { return }
        openWorkspace()
        if isReady { defaults.set(true, forKey: Self.welcomeKey) }
    }

    private func openWorkspace() {
        let savedAccounts = defaults.data(forKey: "accounts").flatMap {
            try? JSONDecoder().decode([GoogleAccount].self, from: $0)
        } ?? []
        let last = defaults.string(forKey: "active-account")
        let activeID = savedAccounts.first(where: { $0.id == last })?.id ?? savedAccounts.first?.id

        // Treat damaged entries like missing credentials so users can reconnect.
        func credential<Value>(_ read: () throws -> Value?) throws -> Value? {
            do { return try read() }
            catch is DecodingError { return nil }
        }

        // Complete the initial Keychain reads before any scene can start syncing.
        do {
            personalClient = try credential(loadClient)
            if let activeID {
                access[activeID] = try credential { try loadTokens(activeID) }
            }
        } catch {
            keychainAccessFailed = true
            defaults.removeObject(forKey: Self.welcomeKey)
            return
        }

        keychainAccessFailed = false
        accounts = savedAccounts
        selectedID = activeID
        hasConfiguration = signInClient != nil
        if let activeID, access[activeID] == nil {
            show(PrismError.reconnect, for: activeID, quiet: false)
        }
        isReady = true
    }

    var account: GoogleAccount? {
        isDemo ? Self.demo : accounts.first { $0.id == selectedID }
    }

    var isDemo: Bool { selectedID == Self.demo.id }
    var lists: [TaskList] { snapshot.lists }
    var usesReleaseClient: Bool { releaseClient != nil }
    private var signInClient: DesktopClient? { releaseClient ?? personalClient }

    func start() {
        guard isReady, refreshLoop == nil else { return }
        refreshLoop = Task { [weak self] in
            await self?.refresh()
            await self?.refreshNotificationPermission()
            var cycles = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(90)) } catch { break }
                await self?.refresh(quiet: true)
                cycles += 1
                if cycles % 4 == 0 { await self?.refreshOtherNotificationAccounts() }
            }
        }
    }

    func refreshNotificationPermission(userRequested: Bool = false) async {
        guard let notifications else { return }
        let ask = userRequested || (!accounts.isEmpty && !requestedNotificationPermission)
        if ask { requestedNotificationPermission = true }
        let before = notificationPermission
        notificationPermission = await notifications.refreshPermission(requestIfNeeded: ask)
        if before != .allowed, notificationPermission == .allowed {
            for (id, workspace) in workspaces { updateNotifications(for: id, snapshot: workspace.snapshot) }
            Task { await refreshOtherNotificationAccounts() }
        }
    }

    private func refreshOtherNotificationAccounts() async {
        guard notificationPermission == .allowed, !saving else { return }
        for account in accounts where account.id != selectedID {
            guard !saving, !Task.isCancelled else { return }
            do { _ = try await loadWorkspace(account.id) }
            catch { show(error, for: account.id, quiet: true) }
        }
    }

    func configureCLI(enabled: Bool) {
        cliIssue = nil
        guard isReady, enabled else {
            cliServer?.stop()
            cliServer = nil
            return
        }
        guard cliServer == nil else { return }
        do {
            cliServer = try PrismSocketServer { [weak self] request in
                guard let self else {
                    return PrismResponse(PrismCLIError(code: "unavailable", message: "Prism is closing."))
                }
                return await self.respondToCLI(request)
            }
        } catch {
            cliIssue = error.localizedDescription
        }
    }

    func importClient(_ url: URL) throws {
        guard !usesReleaseClient else {
            throw PrismError.message("This release already has Google sign-in configured.")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let client = try DesktopClient.read(from: url)
        if let personalClient, !accounts.isEmpty, personalClient.clientID != client.clientID {
            throw PrismError.message("Remove the connected accounts before changing the OAuth client.")
        }
        try Vault.write(client, key: Vault.configurationKey)
        personalClient = client
        hasConfiguration = true
    }

    func signIn(reconnecting expected: GoogleAccount? = nil) {
        guard let client = signInClient else { presentSetup = true; return }
        guard !signingIn, !saving else { return }
        signingIn = true
        error = nil
        signInTask = Task {
            defer {
                signingIn = false
                signInTask = nil
            }
            do {
                let (account, tokens) = try await GoogleAuth.signIn(client: client, hint: expected?.email)
                try Task.checkCancellation()
                if let expected, account.id != expected.id {
                    throw PrismError.message("Choose \(expected.email) in the browser to reconnect that account.")
                }
                try Vault.write(tokens, key: Vault.tokenKey(account.id))
                access[account.id] = tokens
                expired.remove(account.id)
                if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                    accounts[index] = account
                } else {
                    accounts.append(account)
                }
                persistAccounts()
                select(account.id)
                NSApp.activate()
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
                NSApp.activate()
            }
        }
    }

    func cancelSignIn() { signInTask?.cancel() }

    func select(_ id: String) {
        guard !saving, id == Self.demo.id || accounts.contains(where: { $0.id == id }) else { return }
        selectedID = id
        error = nil
        if id != Self.demo.id { defaults.set(id, forKey: "active-account") }
        publish()
        Task {
            await refresh(quiet: workspaces[id] != nil)
            if id != Self.demo.id { await refreshNotificationPermission() }
        }
    }

    func useDemo() {
        if workspaces[Self.demo.id] == nil {
            workspaces[Self.demo.id] = Workspace(snapshot: Self.sample(), fetchedAt: nil)
        }
        select(Self.demo.id)
    }

    func leaveDemo() {
        guard isDemo else { return }
        if let first = accounts.first { select(first.id) } else { resetSelection() }
    }

    func remove(_ account: GoogleAccount) {
        guard !saving, !signingIn else { return }
        do {
            try Vault.remove(key: Vault.tokenKey(account.id))
            refreshes.removeValue(forKey: account.id)?.cancel()
            workspaceLoads.removeValue(forKey: account.id)?.cancel()
            access.removeValue(forKey: account.id)
            workspaces.removeValue(forKey: account.id)
            updateReminders([:], for: account.id)
            notifications?.remove(account: account.id)
            expired.remove(account.id)
            accounts.removeAll { $0.id == account.id }
            persistAccounts()
            if selectedID == account.id {
                if let first = accounts.first { select(first.id) } else { resetSelection() }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func refresh(quiet: Bool = false) async {
        guard let id = selectedID, id != Self.demo.id, !expired.contains(id), !saving else { return }
        do {
            _ = try await loadWorkspace(id)
        } catch {
            show(error, for: id, quiet: quiet && workspaces[id] != nil)
        }
    }

    private func loadWorkspace(_ id: String) async throws -> TaskSnapshot {
        if id == Self.demo.id {
            if let workspace = workspaces[id] { return workspace.snapshot }
            let sample = Self.sample()
            workspaces[id] = Workspace(snapshot: sample, fetchedAt: nil)
            return sample
        }
        if expired.contains(id) { throw PrismError.reconnect }
        if let pending = workspaceLoads[id] { return try await pending.value }

        let before = revision[id, default: 0]
        let pending = Task {
            let data = try await withAPI(for: id) { try await $0.snapshot() }
            try Task.checkCancellation()
            guard accounts.contains(where: { $0.id == id }) else { throw CancellationError() }
            if revision[id, default: 0] == before {
                workspaces[id] = Workspace(snapshot: data, fetchedAt: .now)
                reconcileMovedReminders(for: id, snapshot: data)
                updateNotifications(for: id, snapshot: data)
            }
            return workspaces[id]?.snapshot ?? data
        }
        workspaceLoads[id] = pending
        publish()
        defer {
            workspaceLoads[id] = nil
            publish()
        }
        return try await pending.value
    }

    func reminderDate(for key: TaskKey) -> Date? {
        guard let id = selectedID, let day = reminders[id]?[key], day >= TaskDay(.now) else { return nil }
        return day.date()
    }

    func save(_ draft: TaskDraft, reminder: TaskReminderChange = .preserve) async -> Bool {
        await forSelection { try await saveTask(draft, reminder: reminder, for: $0) } != nil
    }

    private func saveTask(
        _ draft: TaskDraft, reminder: TaskReminderChange = .preserve, for id: String
    ) async throws -> GoogleTask {
        guard draft.valid else {
            throw PrismCLIError(code: "invalid_input", message: "Give the task a title of 1–1,024 characters and notes of up to 8,192 characters.")
        }
        return try await mutate(for: id) { api, snapshot in
            try reminder.validate(today: TaskDay(.now))
            guard snapshot.lists.contains(where: { $0.id == draft.listID }) else { throw Self.missingList }
            let original = draft.key.flatMap { snapshot.item($0)?.task }
            if draft.key != nil && original == nil { throw Self.missingTask }
            if draft.key == nil, let parent = draft.parent {
                let key = TaskKey(listID: draft.listID, taskID: parent)
                guard let task = snapshot.item(key)?.task else { throw Self.missingTask }
                guard !task.isAssigned, task.hidden != true else { throw Self.invalidParent }
            }
            if let api {
                let task = try await api.save(draft, original: original)
                snapshot.put(task, in: draft.listID)
                setReminder(reminder, task: TaskKey(listID: draft.listID, taskID: task.id), for: id)
                return task
            }
            var task = original ?? GoogleTask(id: UUID().uuidString, title: "", parent: draft.parent)
            task.title = draft.trimmedTitle
            task.notes = draft.notes
            task.due = draft.due.map { TaskDay($0).apiValue }
            snapshot.put(task, in: draft.listID)
            if original == nil { Self.reorderDemo(&snapshot, list: draft.listID, taskID: task.id, parent: draft.parent, previous: nil) }
            let key = TaskKey(listID: draft.listID, taskID: task.id)
            setReminder(reminder, task: key, for: id)
            return snapshot.item(key)?.task ?? task
        }
    }

    func toggle(_ key: TaskKey) async {
        guard let task = snapshot.item(key)?.task else { return }
        _ = await forSelection { try await setCompletion(key, done: !task.isDone, for: $0) }
    }

    private func setCompletion(_ key: TaskKey, done: Bool, for id: String) async throws -> GoogleTask {
        return try await mutate(for: id) { api, snapshot in
            guard var task = snapshot.item(key)?.task else { throw Self.missingTask }
            if task.isDone == done { return task }
            if let api {
                task = try await api.complete(key, done: done)
            } else {
                task.status = done ? "completed" : "needsAction"
                task.completed = done ? ISO8601DateFormatter().string(from: .now) : nil
            }
            snapshot.put(task, in: key.listID)
            return task
        }
    }

    func schedule(_ key: TaskKey, for day: TaskDay) async {
        guard let item = snapshot.item(key), item.task.dueDay != day else { return }
        var draft = TaskDraft(item)
        draft.due = day.date()
        _ = await save(draft)
    }

    func move(_ key: TaskKey, to list: String, parent: String? = nil, previous: String? = nil) async {
        _ = await forSelection { try await moveTask(key, to: list, parent: parent, previous: previous, for: $0) }
    }

    private func moveTask(_ key: TaskKey, to list: String, parent: String?, previous: String?, for id: String) async throws -> GoogleTask {
        let task = try await mutate(for: id) { api, snapshot in
            guard let current = snapshot.item(key)?.task else { throw Self.missingTask }
            guard snapshot.lists.contains(where: { $0.id == list }) else { throw Self.missingList }
            guard !current.isAssigned else {
                throw PrismCLIError(code: "invalid_task", message: "Google does not allow moving this assigned task.")
            }
            if let parent {
                let parentKey = TaskKey(listID: list, taskID: parent)
                guard let target = snapshot.item(parentKey)?.task, !target.isAssigned, target.hidden != true else {
                    throw Self.invalidParent
                }
                if key.listID == list, parent == key.taskID || snapshot.descendants(of: key).contains(parent) {
                    throw Self.invalidParent
                }
            }
            if let previous {
                let previousKey = TaskKey(listID: list, taskID: previous)
                guard previousKey != key, let sibling = snapshot.item(previousKey)?.task,
                      sibling.parent == parent, sibling.hidden != true else {
                    throw PrismCLIError(code: "invalid_order", message: "The --after task must be a visible sibling in the destination.")
                }
            }
            if let api {
                let task = try await api.move(key, destination: list, parent: parent, previous: previous)
                if key.listID != list {
                    snapshot.tasks[key.listID]?.removeAll { $0.id == key.taskID }
                    moveReminder(from: key, to: TaskKey(listID: list, taskID: task.id), for: id)
                }
                snapshot.put(task, in: list)
                return task
            }
            if key.listID != list {
                let subgroup = snapshot.descendants(of: key)
                let children = (snapshot.tasks[key.listID] ?? []).filter { subgroup.contains($0.id) }
                snapshot.remove(key)
                for child in children {
                    snapshot.put(child, in: list)
                    moveReminder(from: TaskKey(listID: key.listID, taskID: child.id),
                                 to: TaskKey(listID: list, taskID: child.id), for: id)
                }
                moveReminder(from: key, to: TaskKey(listID: list, taskID: key.taskID), for: id)
            }
            var moved = current
            moved.parent = parent
            snapshot.put(moved, in: list)
            Self.reorderDemo(&snapshot, list: list, taskID: moved.id, parent: parent, previous: previous)
            return snapshot.item(TaskKey(listID: list, taskID: moved.id))?.task ?? moved
        }
        if id != Self.demo.id {
            if let stale = workspaceLoads[id] { _ = try? await stale.value }
            _ = try? await loadWorkspace(id)
        }
        return task
    }

    func moveAbove(_ key: TaskKey, target: TaskKey) async {
        guard key != target, let item = snapshot.item(target), item.task.hidden != true else { return }
        let siblings = snapshot.items(in: item.list).filter {
            $0.task.parent == item.task.parent && $0.id != key && $0.task.hidden != true
        }
        guard let index = siblings.firstIndex(where: { $0.id == target }) else { return }
        let previous = index > 0 ? siblings[index - 1].task.id : nil
        await move(key, to: target.listID, parent: item.task.parent, previous: previous)
    }

    func delete(_ key: TaskKey) async {
        _ = await forSelection { try await deleteTask(key, for: $0) }
    }

    private func deleteTask(_ key: TaskKey, for id: String) async throws {
        try await mutate(for: id) { api, snapshot in
            guard snapshot.item(key) != nil else { throw Self.missingTask }
            try await api?.delete(key)
            let deletedIDs = snapshot.descendants(of: key).union([key.taskID])
            updateReminders((reminders[id] ?? [:]).filter { $0.key.listID != key.listID || !deletedIDs.contains($0.key.taskID) }, for: id)
            snapshot.remove(key)
        }
    }

    func saveList(title: String, id: String?) async -> TaskList? {
        await forSelection { try await putList(title: title, listID: id, for: $0) }
    }

    private func putList(title: String, listID: String?, for id: String) async throws -> TaskList {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf16.count <= 1024 else {
            throw PrismCLIError(code: "invalid_input", message: "Give the list a title of 1–1,024 characters.")
        }
        return try await mutate(for: id) { api, snapshot in
            if let listID, !snapshot.lists.contains(where: { $0.id == listID }) { throw Self.missingList }
            let list: TaskList
            if let api { list = try await api.saveList(title: title, id: listID) }
            else { list = TaskList(id: listID ?? UUID().uuidString, title: title) }
            if let index = snapshot.lists.firstIndex(where: { $0.id == list.id }) {
                snapshot.lists[index] = list
            } else {
                snapshot.lists.append(list)
            }
            return list
        }
    }

    func deleteList(_ id: String) async {
        _ = await forSelection { try await removeList(id, for: $0) }
    }

    private func removeList(_ listID: String, for id: String) async throws {
        try await mutate(for: id) { api, snapshot in
            guard snapshot.lists.contains(where: { $0.id == listID }) else { throw Self.missingList }
            try await api?.deleteList(id: listID)
            updateReminders((reminders[id] ?? [:]).filter { $0.key.listID != listID }, for: id)
            snapshot.lists.removeAll { $0.id == listID }
            snapshot.tasks.removeValue(forKey: listID)
        }
    }

    private func setReminder(_ change: TaskReminderChange, task: TaskKey, for id: String) {
        guard case .set(let day) = change else { return }
        var dates = reminders[id] ?? [:]
        dates[task] = day
        updateReminders(dates, for: id)
    }

    private func moveReminder(from old: TaskKey, to new: TaskKey, for id: String) {
        guard var dates = reminders[id], let day = dates.removeValue(forKey: old) else { return }
        dates[new] = day
        updateReminders(dates, for: id)
    }

    private func reconcileMovedReminders(for id: String, snapshot: TaskSnapshot) {
        guard var dates = reminders[id], !dates.isEmpty else { return }
        let keys = snapshot.tasks.flatMap { listID, tasks in
            tasks.map { TaskKey(listID: listID, taskID: $0.id) }
        }
        let current = Set(keys)
        let locations = Dictionary(grouping: keys, by: \.taskID)
        for key in Array(dates.keys) where !current.contains(key) {
            if let matches = locations[key.taskID], matches.count == 1, let destination = matches.first {
                let day = dates.removeValue(forKey: key)
                if dates[destination] == nil { dates[destination] = day }
            }
        }
        updateReminders(dates, for: id)
    }

    private func updateReminders(_ dates: [TaskKey: TaskDay], for id: String) {
        guard (reminders[id] ?? [:]) != dates else { return }
        reminders[id] = dates.isEmpty ? nil : dates
        if id != Self.demo.id, let stored = try? JSONEncoder().encode(reminders.filter({ $0.key != Self.demo.id })) {
            defaults.set(stored, forKey: "task-reminder-dates")
        }
    }

    private func updateNotifications(for id: String, snapshot: TaskSnapshot) {
        guard id != Self.demo.id else { return }
        notifications?.update(account: id, snapshot: snapshot, reminders: reminders[id] ?? [:])
    }

    private func forSelection<Value>(_ operation: (String) async throws -> Value) async -> Value? {
        guard let id = selectedID else { return nil }
        do {
            return try await operation(id)
        } catch {
            show(error, for: id, quiet: false)
            return nil
        }
    }

    private func mutate<Value>(
        for id: String, _ operation: (GoogleTasksAPI?, inout TaskSnapshot) async throws -> Value
    ) async throws -> Value {
        if expired.contains(id) { throw PrismError.reconnect }
        guard !saving, !signingIn else {
            throw PrismCLIError(code: "busy", message: "Prism is saving changes or connecting an account. Try again.")
        }
        saving = true
        revision[id, default: 0] += 1
        if id == selectedID { error = nil }
        defer {
            revision[id, default: 0] += 1
            saving = false
        }
        var change = workspaces[id]?.snapshot ?? TaskSnapshot()
        let result: Value
        if id == Self.demo.id {
            result = try await operation(nil, &change)
        } else {
            result = try await withAPI(for: id) { client in
                try await operation(client, &change)
            }
        }
        workspaces[id] = Workspace(snapshot: change, fetchedAt: workspaces[id]?.fetchedAt)
        updateNotifications(for: id, snapshot: change)
        publish()
        return result
    }

    private func withAPI<Value>(for id: String, _ operation: (GoogleTasksAPI) async throws -> Value) async throws -> Value {
        let client = try await api(for: id)
        do {
            return try await operation(client)
        } catch let error as PrismError where error.isUnauthorized {
            let replacement = try await api(for: id, force: true)
            return try await operation(replacement)
        }
    }

    private static let missingList = PrismCLIError(code: "list_not_found", message: "That task list could not be found.")
    private static let missingTask = PrismCLIError(code: "task_not_found", message: "That task could not be found in the list.")
    private static let invalidParent = PrismCLIError(code: "invalid_parent", message: "Choose an eligible parent task in the destination list.")

    func respondToCLI(_ request: PrismRequest) async -> PrismResponse {
        var accountID: String?
        do {
            guard request.version == 1 else {
                throw PrismCLIError(code: "version_mismatch", message: "Rebuild the Prism app and CLI together.")
            }
            if request.command == .accounts {
                let summaries = accounts.map {
                    PrismCLIAccount(email: $0.email, name: $0.displayName, selected: $0.id == selectedID,
                                    needsReconnect: expired.contains($0.id))
                }
                return PrismResponse(PrismResult(accounts: summaries))
            }
            let account = try resolveAccount(request)
            accountID = account.id
            let result = try await executeCLI(request, for: account)
            return PrismResponse(result)
        } catch let error as PrismCLIError {
            return PrismResponse(error)
        } catch let error as PrismError {
            if let accountID, case .reconnect = error {
                show(error, for: accountID, quiet: false)
                return PrismResponse(PrismCLIError(code: "reconnect_required", message: error.localizedDescription))
            }
            return PrismResponse(PrismCLIError(code: "google_error", message: error.localizedDescription))
        } catch {
            return PrismResponse(PrismCLIError(code: "operation_failed", message: error.localizedDescription))
        }
    }

    private func resolveAccount(_ request: PrismRequest) throws -> GoogleAccount {
        if request.demo {
            guard request.account == nil else {
                throw PrismCLIError(code: "invalid_input", message: "Use either --demo or --account.")
            }
            return Self.demo
        }
        if let identifier = request.account {
            guard let account = accounts.first(where: { $0.email.caseInsensitiveCompare(identifier) == .orderedSame }) else {
                throw PrismCLIError(code: "account_not_found", message: "That Google account is not connected in Prism.")
            }
            return account
        }
        if accounts.count == 1, let account = accounts.first { return account }
        if accounts.isEmpty {
            throw PrismCLIError(code: "no_account", message: "Connect a Google account in Prism Tasks or use --demo.")
        }
        throw PrismCLIError(code: "account_required", message: "More than one Google account is connected. Pick an email with --account.")
    }

    private func executeCLI(_ request: PrismRequest, for account: GoogleAccount) async throws -> PrismResult {
        let id = account.id
        if expired.contains(id) { throw PrismError.reconnect }
        let data: TaskSnapshot
        if request.command != .sync, let workspace = workspaces[id],
           id == Self.demo.id || (workspace.fetchedAt?.timeIntervalSinceNow ?? -.infinity) > -5 {
            data = workspace.snapshot
        } else {
            data = try await loadWorkspace(id)
        }

        var result = PrismResult(account: account.email)
        switch request.command {
        case .accounts:
            break
        case .sync:
            result.listCount = data.lists.count
            result.taskCount = data.tasks.values.reduce(0) { $0 + $1.count }
        case .lists:
            result.lists = data.lists
        case .createList:
            result.list = try await putList(title: required(request.title, "--title"), listID: nil, for: id)
        case .renameList:
            let list = try resolveList(request.list, in: data, option: "--list")
            result.list = try await putList(title: required(request.title, "--title"), listID: list.id, for: id)
        case .deleteList:
            try confirmDeletion(request)
            let list = try resolveList(request.list, in: data, option: "--list")
            try await removeList(list.id, for: id)
            result.deletedID = list.id
        case .tasks:
            let lists = try request.list.map { [try resolveList($0, in: data, option: "--list")] } ?? data.lists
            let status = request.status ?? "open"
            guard ["open", "completed", "all"].contains(status) else {
                throw PrismCLIError(code: "invalid_input", message: "Status must be open, completed, or all.")
            }
            let due = try parseCLIDate(request.due)
            var remaining = request.limit ?? 100
            guard (1...5000).contains(remaining) else {
                throw PrismCLIError(code: "invalid_input", message: "Limit must be between 1 and 5,000.")
            }
            let offset = request.offset ?? 0
            guard offset >= 0 else { throw PrismCLIError(code: "invalid_input", message: "Offset cannot be negative.") }
            var matches = 0
            var returned: [PrismCLITask] = []
            let query = request.query?.split(whereSeparator: \.isWhitespace) ?? []
            for list in lists {
                for item in data.items(in: list) {
                    if status != "all", item.task.isDone != (status == "completed") { continue }
                    if let due, item.task.dueDay != due { continue }
                    if !query.isEmpty {
                        let text = item.task.title + "\n" + (item.task.notes ?? "")
                        if !query.allSatisfy({ text.localizedStandardContains(String($0)) }) { continue }
                    }
                    if matches >= offset, remaining > 0 {
                        returned.append(PrismCLITask(item))
                        remaining -= 1
                    }
                    matches += 1
                }
            }
            result.tasks = returned
            result.matchedCount = matches
            result.offset = offset
            if offset < matches, offset + returned.count < matches {
                result.nextOffset = offset + returned.count
            }
        case .createTask:
            let list = try resolveList(request.list, in: data, option: "--list")
            let due = try parseCLIDate(request.due)
            var draft = TaskDraft(listID: list.id, parent: request.parent, title: try required(request.title, "--title"), due: due?.date())
            draft.notes = request.notes ?? ""
            let task = try await saveTask(draft, for: id)
            result.task = PrismCLITask(TaskItem(list: list, task: task))
        case .getTask, .editTask, .completeTask, .reopenTask, .moveTask, .deleteTask:
            let list = try resolveList(request.list, in: data, option: "--list")
            let taskID = try required(request.task, "--task")
            let key = TaskKey(listID: list.id, taskID: taskID)
            guard let item = data.item(key) else { throw Self.missingTask }
            result = try await applyCLI(request, item: item, in: data, for: account)
        }
        return result
    }

    private func applyCLI(_ request: PrismRequest, item: TaskItem, in data: TaskSnapshot, for account: GoogleAccount) async throws -> PrismResult {
        var result = PrismResult(account: account.email)
        switch request.command {
        case .getTask:
            result.task = PrismCLITask(item)
        case .editTask:
            guard request.title != nil || request.notes != nil || request.due != nil || request.clearDue else {
                throw PrismCLIError(code: "invalid_input", message: "Supply at least one task field to edit.")
            }
            guard !(request.clearDue && request.due != nil) else {
                throw PrismCLIError(code: "invalid_input", message: "Use either --due or --clear-due.")
            }
            if item.task.isAssigned, request.notes != nil {
                throw PrismCLIError(code: "invalid_task", message: "Edit assignment notes at their source.")
            }
            var draft = TaskDraft(item)
            if let title = request.title { draft.title = title }
            if let notes = request.notes { draft.notes = notes }
            if request.clearDue { draft.due = nil }
            if let due = try parseCLIDate(request.due) { draft.due = due.date() }
            let task = try await saveTask(draft, for: account.id)
            result.task = PrismCLITask(TaskItem(list: item.list, task: task))
        case .completeTask, .reopenTask:
            let task = try await setCompletion(item.id, done: request.command == .completeTask, for: account.id)
            result.task = PrismCLITask(TaskItem(list: item.list, task: task))
        case .moveTask:
            let list = try request.destination.map { try resolveList($0, in: data, option: "--to") } ?? item.list
            let task = try await moveTask(item.id, to: list.id, parent: request.parent, previous: request.after, for: account.id)
            result.task = PrismCLITask(TaskItem(list: list, task: task))
        case .deleteTask:
            try confirmDeletion(request)
            try await deleteTask(item.id, for: account.id)
            result.deletedID = item.task.id
        default:
            throw PrismCLIError(code: "invalid_request", message: "That command does not operate on a task.")
        }
        return result
    }

    private func required(_ value: String?, _ option: String) throws -> String {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PrismCLIError(code: "invalid_input", message: "Supply \(option).")
        }
        return value
    }

    private func resolveList(_ value: String?, in data: TaskSnapshot, option: String) throws -> TaskList {
        let key = try required(value, option)
        if let byID = data.lists.first(where: { $0.id == key }) { return byID }
        let matches = data.lists.filter { $0.title.caseInsensitiveCompare(key) == .orderedSame }
        if matches.count == 1, let list = matches.first { return list }
        if matches.isEmpty { throw Self.missingList }
        throw PrismCLIError(code: "ambiguous_list", message: "More than one list has that name. Use its ID from prism lists.")
    }

    private func parseCLIDate(_ value: String?) throws -> TaskDay? {
        guard let value else { return nil }
        guard value.count == 10, let date = TaskDay(googleDate: value) else {
            throw PrismCLIError(code: "invalid_date", message: "Use a real calendar date in YYYY-MM-DD format.")
        }
        return date
    }

    private func confirmDeletion(_ request: PrismRequest) throws {
        if !request.confirmed {
            throw PrismCLIError(code: "confirmation_required", message: "Pass --yes to confirm deletion.")
        }
    }

    private func api(for id: String, force: Bool = false) async throws -> GoogleTasksAPI {
        if let pending = refreshes[id] { return try await pending.value }
        let stored = try access[id] ?? loadTokens(id)
        guard let stored, let client = [releaseClient, personalClient].compactMap({ $0 })
            .first(where: { $0.clientID == stored.clientID }) else { throw PrismError.reconnect }
        if !force, stored.expiry.timeIntervalSinceNow > 60 {
            access[id] = stored
            return GoogleTasksAPI(accessToken: stored.accessToken)
        }
        let pending = Task {
            let new = try await GoogleAuth.refresh(client: client, tokens: stored)
            try Task.checkCancellation()
            guard accounts.contains(where: { $0.id == id }) else { throw CancellationError() }
            if let current = access[id], current.clientID != stored.clientID || current.refreshToken != stored.refreshToken {
                return GoogleTasksAPI(accessToken: current.accessToken)
            }
            try Vault.write(new, key: Vault.tokenKey(id))
            access[id] = new
            return GoogleTasksAPI(accessToken: new.accessToken)
        }
        refreshes[id] = pending
        defer { refreshes.removeValue(forKey: id) }
        return try await pending.value
    }

    private func show(_ failure: Error, for id: String, quiet: Bool) {
        if let error = failure as? PrismError, case .reconnect = error {
            expired.insert(id)
            if selectedID == id { self.error = error.localizedDescription; publish() }
        } else if selectedID == id, !quiet, !(failure is CancellationError) {
            error = failure.localizedDescription
        }
    }

    private func publish() {
        let workspace = selectedID.flatMap { workspaces[$0] }
        let data = workspace?.snapshot ?? TaskSnapshot()
        if snapshot != data { snapshot = data }
        lastSync = workspace?.fetchedAt
        syncing = selectedID.map { workspaceLoads[$0] != nil } ?? false
        needsReconnect = selectedID.map { expired.contains($0) } ?? false
    }

    private func persistAccounts() {
        if let data = try? JSONEncoder().encode(accounts) { defaults.set(data, forKey: "accounts") }
    }

    private func resetSelection() {
        selectedID = nil
        error = nil
        defaults.removeObject(forKey: "active-account")
        publish()
    }

    private static func reorderDemo(
        _ snapshot: inout TaskSnapshot, list: String, taskID: String, parent: String?, previous: String?
    ) {
        var siblings = (snapshot.tasks[list] ?? []).filter { $0.parent == parent && $0.id != taskID }
            .sorted { ($0.position ?? "", $0.id) < ($1.position ?? "", $1.id) }
        guard let task = snapshot.tasks[list]?.first(where: { $0.id == taskID }) else { return }
        let index = siblings.firstIndex(where: { $0.id == previous }).map { $0 + 1 } ?? 0
        siblings.insert(task, at: index)
        for (index, var sibling) in siblings.enumerated() {
            sibling.position = String(format: "%08d", index)
            snapshot.put(sibling, in: list)
        }
    }

    private static func sample() -> TaskSnapshot {
        func task(
            _ id: String, _ title: String, _ position: Int, notes: String? = nil, days: Int? = nil,
            parent: String? = nil, done: Bool = false
        ) -> GoogleTask {
            let due = days.flatMap { Calendar.current.date(byAdding: .day, value: $0, to: .now) }
                .map { TaskDay($0).apiValue }
            return GoogleTask(id: id, title: title, notes: notes, status: done ? "completed" : "needsAction",
                              due: due, parent: parent, position: String(format: "%08d", position))
        }
        let lists = [
            TaskList(id: "studio", title: "Studio"),
            TaskList(id: "home", title: "Personal"),
            TaskList(id: "someday", title: "Someday")
        ]
        return TaskSnapshot(lists: lists, tasks: [
            "studio": [
                task("outline", "Outline the winter field guide", 0, notes: "Start with the trail notes and the reference photos.", days: 0),
                task("references", "Choose three reference photos", 0, days: 0, parent: "outline"),
                task("mockup", "Send the first layout for feedback", 1, notes: "Share a PDF with the team.", days: 1),
                task("review", "Review the print proofs", 2, days: 5),
                task("moodboard", "Collect type and color references", 3, days: 0, done: true)
            ],
            "home": [
                task("tickets", "Book the Saturday train", 0, days: -2),
                task("plants", "Water the windowsill herbs", 1, days: 0),
                task("camera", "Pick up the camera from repair", 2, days: 3)
            ],
            "someday": [
                task("class", "Find a ceramics workshop", 0, notes: "Look for a weekend class with a small group."),
                task("music", "Make a playlist for the night train", 1)
            ]
        ])
    }
}
