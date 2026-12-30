import AppKit
import SwiftUI

enum Destination: Hashable {
    case today, upcoming, calendar, all, list(String)

    var symbol: String {
        switch self {
        case .today: return "sun.max"
        case .upcoming: return "calendar.badge.clock"
        case .calendar: return "calendar"
        case .all: return "tray.full"
        case .list: return "list.bullet"
        }
    }

    var title: String {
        switch self {
        case .today: return "Today"
        case .upcoming: return "Upcoming"
        case .calendar: return "Calendar"
        case .all: return "All Tasks"
        case .list: return "List"
        }
    }
}

enum TaskLayout: String, CaseIterable, Identifiable {
    case list = "List", board = "Board", compact = "Compact"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .list: return "list.bullet"
        case .board: return "rectangle.split.3x1"
        case .compact: return "line.3.horizontal"
        }
    }
}

enum TaskSort: String, CaseIterable, Identifiable {
    case manual = "List order", due = "Due date", title = "Title"
    var id: String { rawValue }
}

enum WorkspaceSheet: Identifiable {
    case task(TaskDraft), list(TaskList?), setup, preferences

    var id: String {
        switch self {
        case .task(let draft): return draft.id.uuidString
        case .list(let list): return "list-" + (list?.id ?? "new")
        case .setup: return "setup"
        case .preferences: return "preferences"
        }
    }
}

struct PendingDeletion: Identifiable {
    let title: String
    let detail: String
    let action: () -> Void
    var id: String { title }
}

struct WorkspaceView: View {
    @ObservedObject var store: TaskStore
    let palette: Palette
    @State private var destination: Destination = .today
    @State private var query = ""
    @State private var selectedDay = TaskDay(.now)
    @State private var sheet: WorkspaceSheet?
    @State private var deletion: PendingDeletion?
    @State private var openGroups = Set<String>()
    @State private var dateNow = Date()
    @State private var accountsOpen = false
    @FocusState private var searchFocused: Bool
    @AppStorage("layout") private var layout: TaskLayout = .list
    @AppStorage("sort") private var sort: TaskSort = .manual
    @AppStorage("show-completed") private var showCompleted = true

    private var today: TaskDay { TaskDay(dateNow) }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var currentList: TaskList? {
        guard case .list(let id) = destination else { return nil }
        return store.lists.first { $0.id == id }
    }

    private var allItems: [TaskItem] { store.lists.flatMap { store.snapshot.items(in: $0) } }
    private var openToday: Int { allItems.filter { !$0.task.isDone && $0.task.dueDay == today }.count }
    private var canWrite: Bool { !store.saving && !store.needsReconnect }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 212)
            Rectangle().fill(palette.border).frame(width: 1)
            VStack(spacing: 0) {
                toolbar
                if let error = store.error { errorBanner(error) }
                if store.signingIn { signingBanner }
                if store.account == nil { welcome }
                else if store.syncing && store.lastSync == nil && store.lists.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text("Loading Google Tasks…").foregroundStyle(palette.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    workspace
                }
            }
            .background(palette.canvas)
        }
        .foregroundStyle(palette.ink)
        .frame(minWidth: 820, minHeight: 575)
        .tint(palette.accent)
        .sheet(item: $sheet) { content in
            switch content {
            case .task(let draft):
                TaskEditor(store: store, draft: draft, palette: palette)
            case .list(let list):
                ListEditor(store: store, existing: list, palette: palette) { destination = .list($0.id); query = "" }
            case .setup:
                GoogleSetupView(store: store, palette: palette)
            case .preferences:
                PreferencesView(store: store, palette: palette) { sheet = nil; store.presentSetup = true }
            }
        }
        .alert(item: $deletion) { pending in
            Alert(title: Text(pending.title), message: Text(pending.detail),
                  primaryButton: .destructive(Text("Delete"), action: pending.action), secondaryButton: .cancel())
        }
        .onChange(of: store.presentSetup, initial: true) { _, present in
            if present {
                if sheet == nil {
                    sheet = .setup
                } else {
                    sheet = nil
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        sheet = .setup
                    }
                }
                store.presentSetup = false
            }
        }
        .onChange(of: store.selectedID) { _, _ in
            if case .task = sheet { sheet = nil }
            if case .list = sheet { sheet = nil }
            deletion = nil
            destination = .today
            query = ""
            selectedDay = today
            openGroups = []
        }
        .onChange(of: store.lists) { _, _ in
            if case .list(let id) = destination, !store.lists.contains(where: { $0.id == id }) {
                destination = .all
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .prismAddTask)) { _ in newTask() }
        .onReceive(NotificationCenter.default.publisher(for: .prismFind)) { _ in searchFocused = true }
        .onReceive(NotificationCenter.default.publisher(for: .prismSettings)) { _ in sheet = .preferences }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            dateNow = .now
            Task {
                await store.refreshNotificationPermission()
                await store.refresh(quiet: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in dateNow = .now }
        .task { store.start() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                PrismMark(size: 30)
                Text("Prism Tasks").font(.system(size: 17, weight: .semibold))
            }
            .padding(.leading, 17)
            .padding(.top, 44)
            .padding(.bottom, 28)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    sidebarLabel("Workspace")
                        .padding(.bottom, 5)
                    sidebarButton(.today, count: openToday)
                    sidebarButton(.upcoming)
                    sidebarButton(.calendar)
                    sidebarButton(.all)

                    HStack {
                        sidebarLabel("My Lists")
                        Spacer()
                        GlyphButton(icon: "plus", help: "New list", palette: palette) { sheet = .list(nil) }
                            .disabled(store.account == nil || !canWrite)
                    }
                    .padding(.top, 21)
                    .padding(.trailing, 1)
                    ForEach(store.lists) { list in
                        sidebarButton(.list(list.id), list: list, count: store.snapshot.tasks[list.id]?.filter { !$0.isDone }.count)
                            .dropDestination(for: TaskDrag.self) { payload, _ in
                                drop(payload) { key in
                                    guard key.listID != list.id else { return }
                                    await store.move(key, to: list.id)
                                }
                            }
                            .contextMenu { listMenu(list) }
                    }
                    if store.lists.isEmpty && store.account != nil && !store.syncing {
                        Text("Your lists appear here").font(.system(size: 12)).foregroundStyle(palette.muted)
                            .padding(.horizontal, 10).padding(.bottom, 12)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)

            Divider().overlay(palette.border)
                .padding(.horizontal, 16)

            accountMenu
                .padding(.horizontal, 12)
                .padding(.top, 8)
            HStack(spacing: 6) {
                Circle()
                    .fill(store.lastSync != nil && !store.needsReconnect && store.error == nil ? palette.success : palette.muted.opacity(0.7))
                    .frame(width: 5, height: 5)
                Text(syncText).font(.system(size: 11)).lineLimit(1)
                Spacer()
                GlyphButton(icon: "gearshape", help: "Settings", palette: palette) { sheet = .preferences }
            }
            .foregroundStyle(palette.muted)
            .padding(.leading, 20)
            .padding(.trailing, 13)
            .padding(.bottom, 9)
        }
        .background(palette.sidebar)
        .ignoresSafeArea(edges: .top)
    }

    private func sidebarLabel(_ label: String) -> some View {
        Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.muted)
            .padding(.leading, 10)
    }

    private func sidebarButton(_ item: Destination, list: TaskList? = nil, count: Int? = nil) -> some View {
        let selected = item == destination && !isSearching
        return Button {
            destination = item
            query = ""
            searchFocused = false
        } label: {
            HStack(spacing: 10) {
                Group {
                    if let list {
                        RoundedRectangle(cornerRadius: 3).fill(palette.listColor(list.id)).frame(width: 9, height: 9)
                    } else {
                        Image(systemName: item.symbol).font(.system(size: 13, weight: .medium))
                    }
                }
                .frame(width: 17)
                Text(list?.title ?? item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let count, count > 0 {
                    Text(count, format: .number)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(selected ? palette.surface.opacity(0.72) : palette.border.opacity(0.65), in: Capsule())
                }
            }
            .foregroundStyle(selected ? palette.accent : palette.ink)
            .padding(.horizontal, 10)
            .frame(height: 35)
            .background(selected ? palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.account == nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var accountMenu: some View {
        Button {
            accountsOpen.toggle()
        } label: {
            HStack(spacing: 9) {
                if let account = store.account {
                    Text(store.isDemo ? "P" : account.initials)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .foregroundStyle(palette.accent)
                        .background(palette.accentSoft, in: Circle())
                } else {
                    Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 20))
                        .frame(width: 28, height: 28).foregroundStyle(palette.accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.account?.displayName ?? "Connect Google")
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    if let account = store.account, !store.isDemo {
                        Text(account.email).font(.system(size: 10)).foregroundStyle(palette.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(palette.muted)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(palette.accentSoft.opacity(accountsOpen ? 1 : 0.6), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.saving || store.signingIn)
        .accessibilityLabel("Google accounts")
        .accessibilityValue(store.account?.email ?? "No account connected")
        .popover(isPresented: $accountsOpen, arrowEdge: .trailing) {
            accountPicker
        }
    }

    private var accountPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Google Accounts")
                .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 8).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            if !store.accounts.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(store.accounts) { account in
                            accountAction(account.email, icon: account.id == store.selectedID ? "checkmark" : "person.crop.circle") {
                                store.select(account.id)
                            }
                            .accessibilityValue(account.id == store.selectedID ? "Current account" : "")
                        }
                    }
                }
                .frame(height: CGFloat(min(store.accounts.count, 6)) * 30 + 2)
                Divider().padding(.vertical, 4)
            }
            accountAction("Add Google Account…", icon: "person.badge.plus") { store.signIn() }
            if let account = store.account, !store.isDemo {
                accountAction("Reconnect Current Account…", icon: "arrow.clockwise") { store.signIn(reconnecting: account) }
                accountAction("Remove Current Account from This Mac", icon: "person.badge.minus") { store.remove(account) }
            }
            Divider().padding(.vertical, 4)
            if store.isDemo {
                accountAction("Leave Demo", icon: "arrow.turn.up.left") { store.leaveDemo() }
            } else {
                accountAction("Open Demo Workspace", icon: "sparkles") { store.useDemo() }
            }
        }
        .padding(11)
        .frame(width: 280, alignment: .leading)
        .background(palette.surface)
        .foregroundStyle(palette.ink)
    }

    private func accountAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            accountsOpen = false
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(palette.accent).frame(width: 16)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var syncText: String {
        if store.isDemo { return "Demo workspace" }
        if store.needsReconnect { return "Reconnect required" }
        if store.saving { return "Saving…" }
        if store.syncing { return "Syncing…" }
        if let date = store.lastSync { return "Synced at " + date.formatted(.dateTime.hour().minute()) }
        return store.account == nil ? "No account connected" : "Waiting for sync"
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                TextField("Search tasks and notes", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                    .accessibilityLabel("Search tasks and notes")
                    .onExitCommand { query = ""; searchFocused = false }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(palette.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                } else {
                    Text("⌘F").font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.muted)
                }
            }
            .padding(.horizontal, 10)
            .frame(width: 254, height: 34)
            .panel(palette, radius: 8)
            .disabled(store.account == nil)

            Spacer(minLength: 10)

            if store.account != nil {
                if store.syncing {
                    ProgressView().controlSize(.small).frame(width: 30).accessibilityLabel("Syncing")
                } else {
                    GlyphButton(icon: "arrow.clockwise", help: "Sync now (⌘R)", palette: palette) {
                        Task { await store.refresh() }
                    }
                    .disabled(store.isDemo || store.needsReconnect)
                }
                PrimaryButton(title: "New Task", icon: "plus", palette: palette, action: { newTask() })
                    .disabled(!canWrite || store.lists.isEmpty)
            }
        }
        .padding(.horizontal, 27)
        .frame(height: 59)
        .background(alignment: .bottom) {
            Rectangle().fill(palette.border).frame(height: 1)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(palette.warning)
            Text(message).font(.system(size: 12)).textSelection(.enabled)
            Spacer()
            if store.needsReconnect, let account = store.account {
                Button("Reconnect") { store.signIn(reconnecting: account) }
            }
            GlyphButton(icon: "xmark", help: "Dismiss message", palette: palette) { store.error = nil }
        }
        .padding(.horizontal, 26).padding(.vertical, 4)
        .background(palette.warning.opacity(0.08))
    }

    private var signingBanner: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Finish connecting in your browser.").font(.system(size: 12))
            Spacer()
            Button("Cancel") { store.cancelSignIn() }
        }
        .padding(.horizontal, 26).padding(.vertical, 9)
        .background(palette.accentSoft)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            PrismMark(size: 84)
                .padding(.bottom, 5)
            Text("A home for your\nGoogle Tasks.")
                .font(.system(size: 42, weight: .semibold)).tracking(-1.9)
                .fixedSize(horizontal: false, vertical: true)
            Text("See what’s due, organize your lists, and switch between work and personal accounts.")
                .font(.system(size: 15))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 382, alignment: .leading)
            HStack(spacing: 14) {
                PrimaryButton(title: "Connect Google", icon: "person.badge.plus", palette: palette) { store.signIn() }
                    .disabled(store.signingIn)
                Button("Explore Demo") { store.useDemo() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }
            .padding(.top, 4)
        }
        .padding(45)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background {
            RadialGradient(colors: [palette.accentSoft, palette.canvas], center: .init(x: 0.6, y: 0.25), startRadius: 0, endRadius: 380)
        }
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 17) {
            heading
            if isSearching {
                scrolling { searchResults }
            } else {
                switch destination {
                case .today: scrolling { todayView }
                case .upcoming: scrolling { upcomingView }
                case .calendar:
                    MonthView(day: $selectedDay, today: today, palette: palette, items: allItems, canWrite: canWrite,
                              schedule: { drag, day in drop([drag]) { await store.schedule($0, for: day) } }) {
                        newTask(due: selectedDay.date())
                    } rows: { taskRows($0, group: "calendar-" + selectedDay.key, displayList: true) }
                case .all, .list:
                    if layout == .board { boardView }
                    else { scrolling { listView } }
                }
            }
        }
        .padding(.horizontal, 27)
        .padding(.top, 21)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func scrolling<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 25)
        }
        .defaultScrollAnchor(.top)
    }

    private var heading: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                if destination == .today && !isSearching {
                    Text(dateNow.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
                Text(isSearching ? "Search" : currentList?.title ?? destination.title)
                    .font(.system(size: 35, weight: .semibold)).tracking(-1.4)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 5)
            if let list = currentList, !isSearching {
                Menu { listMenu(list) } label: {
                    Image(systemName: "ellipsis").frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("List actions")
            }
            if !isSearching && (destination == .all || currentList != nil) {
                layoutSelector
            }
            if destination != .calendar || isSearching {
                Menu {
                    Toggle("Show Completed", isOn: $showCompleted)
                    if destination == .all || currentList != nil {
                        Divider()
                        Picker("Sort", selection: $sort) {
                            ForEach(TaskSort.allCases) { mode in Text(mode.rawValue).tag(mode) }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.muted)
                        .frame(width: 24, height: 27)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("View options")
                .accessibilityLabel("View options")
            }
        }
    }

    private var layoutSelector: some View {
        HStack(spacing: 2) {
            ForEach(TaskLayout.allCases) { mode in
                Button {
                    layout = mode
                } label: {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(layout == mode ? palette.accent : palette.muted)
                        .frame(width: 31, height: 25)
                        .background(layout == mode ? palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(mode.rawValue + " view")
                .accessibilityLabel(mode.rawValue + " view")
                .accessibilityAddTraits(layout == mode ? .isSelected : [])
            }
        }
        .padding(3)
        .panel(palette, radius: 8)
    }

    private var todayView: some View {
        let dueToday = allItems.filter { $0.task.dueDay == today }
        let overdue = allItems.filter { item in
            guard let due = item.task.dueDay else { return false }
            return !item.task.isDone && due < today
        }.sorted { ($0.task.due ?? "") < ($1.task.due ?? "") }
        let done = dueToday.count - openToday
        return Group {
            todaySummary(done: done, total: dueToday.count, overdue: overdue.count)
            if !overdue.isEmpty {
                groupTitle("Overdue", count: overdue.count, icon: "clock", color: palette.warning)
                taskRows(overdue, group: "overdue", displayList: true)
            }
            groupTitle("Due today", count: dueToday.count, icon: "sun.max", color: palette.accent)
            if dueToday.isEmpty {
                empty("Nothing due today", detail: "Tasks scheduled for today appear here.", icon: "sun.max")
            } else {
                taskRows(dueToday, group: "today", displayList: true)
            }
        }
    }

    private func todaySummary(done: Int, total: Int, overdue: Int) -> some View {
        HStack(spacing: 15) {
            ZStack {
                Circle().strokeBorder(palette.accent.opacity(0.2), lineWidth: 4)
                Circle().trim(from: 0, to: total == 0 ? 0 : CGFloat(done) / CGFloat(total))
                    .stroke(palette.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .padding(2)
                    .rotationEffect(.degrees(-90))
                Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.accent)
            }
            .frame(width: 42, height: 42)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Daily progress").font(.system(size: 15, weight: .semibold))
                Text("\(done) of \(total) due today completed").font(.system(size: 12)).foregroundStyle(palette.muted)
            }
            Spacer()
            if overdue > 0 {
                Label("\(overdue) overdue", systemImage: "clock")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.warning)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(palette.warning.opacity(0.10), in: Capsule())
            }
        }
        .padding(15)
        .background {
            RoundedRectangle(cornerRadius: 15).fill(
                LinearGradient(colors: [palette.accentSoft, palette.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
            )
        }
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(palette.border, lineWidth: 1).allowsHitTesting(false) }
    }

    private var upcomingView: some View {
        let groups = Dictionary(grouping: allItems.compactMap { item -> (TaskDay, TaskItem)? in
            guard let day = item.task.dueDay, day > today, showCompleted || !item.task.isDone else { return nil }
            return (day, item)
        }, by: { $0.0 })
        return Group {
            if groups.isEmpty { empty("No upcoming tasks", detail: "Give a task a future due date to see it here.", icon: "calendar.badge.clock") }
            ForEach(groups.keys.sorted(), id: \.self) { date in
                let tasks = (groups[date] ?? []).map { $0.1 }
                groupTitle(date.date()?.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) ?? date.key,
                           count: tasks.count, icon: "calendar", color: palette.accent)
                taskRows(tasks, group: date.key, displayList: true)
            }
        }
    }

    private var searchResults: some View {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let items = allItems.filter { item in
            let haystack = item.task.title + "\n" + (item.task.notes ?? "") + "\n" + item.list.title
            return (showCompleted || !item.task.isDone) && terms.allSatisfy {
                haystack.localizedStandardContains(String($0))
            }
        }
        return Group {
            if items.isEmpty {
                empty("No matching tasks", detail: "Try a different title, note, or list name.", icon: "magnifyingglass")
            } else {
                groupTitle("Matches", count: items.count, icon: "magnifyingglass", color: palette.accent)
                taskRows(items, group: "search", displayList: true, flattened: true, expandDone: true)
            }
        }
    }

    private var listView: some View {
        let groups = currentList.map { [$0] } ?? store.lists
        return Group {
            if groups.isEmpty { noLists }
            ForEach(groups) { list in
                let items = sorted(store.snapshot.items(in: list))
                if currentList == nil {
                    groupTitle(list.title, count: items.filter { !$0.task.isDone }.count, icon: "list.bullet", color: palette.listColor(list.id))
                }
                taskRows(items, group: "list-" + list.id, displayList: false, flattened: sort != .manual)
                if items.isEmpty {
                    Button("Add a task", systemImage: "plus") { newTask(in: list.id) }
                        .buttonStyle(.bordered)
                        .disabled(!canWrite)
                }
            }
        }
    }

    private var boardView: some View {
        let groups = currentList.map { [$0] } ?? store.lists
        return Group {
            if groups.isEmpty { noLists }
            else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(groups) { list in boardColumn(list) }
                    }
                    .padding(.bottom, 17)
                }
            }
        }
    }

    private func boardColumn(_ list: TaskList) -> some View {
        let items = sorted(store.snapshot.items(in: list))
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                groupTitle(list.title, count: items.filter { !$0.task.isDone }.count, icon: "list.bullet", color: palette.listColor(list.id))
                Spacer(minLength: 0)
                GlyphButton(icon: "plus", help: "Add task to " + list.title, palette: palette) { newTask(in: list.id) }
                    .disabled(!canWrite)
            }
            ScrollView {
                taskRows(items, group: "board-" + list.id, displayList: false, flattened: sort != .manual, card: true)
                if items.isEmpty {
                    Text("Drop a task here").font(.system(size: 12)).foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity, minHeight: 58)
                }
            }
        }
        .padding(10)
        .frame(width: 262)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(palette.sidebar.opacity(0.54), in: RoundedRectangle(cornerRadius: 13))
        .dropDestination(for: TaskDrag.self) { payload, _ in
            drop(payload) { key in
                guard key.listID != list.id else { return }
                await store.move(key, to: list.id)
            }
        }
    }

    private var noLists: some View {
        VStack(alignment: .leading, spacing: 10) {
            empty("No task lists", detail: "Create a list to start organizing your tasks.", icon: "tray")
            Button("New List", systemImage: "plus") { sheet = .list(nil) }
                .buttonStyle(.borderedProminent).disabled(!canWrite)
        }
    }

    private func sorted(_ items: [TaskItem]) -> [TaskItem] {
        switch sort {
        case .manual: return items
        case .due:
            return items.sorted { lhs, rhs in
                let a = lhs.task.dueDay?.key ?? "9999"
                let b = rhs.task.dueDay?.key ?? "9999"
                return a == b ? lhs.task.title.localizedStandardCompare(rhs.task.title) == .orderedAscending : a < b
            }
        case .title:
            return items.sorted { $0.task.title.localizedStandardCompare($1.task.title) == .orderedAscending }
        }
    }

    private func taskRows(
        _ items: [TaskItem], group: String, displayList: Bool, flattened: Bool = false,
        expandDone: Bool = false, card: Bool = false
    ) -> some View {
        let open = items.filter { !$0.task.isDone }
        let done = items.filter(\.task.isDone)
        return VStack(alignment: .leading, spacing: card ? 6 : 0) {
            ForEach(open) { item in row(item, displayList: displayList, flattened: flattened, card: card) }
            if showCompleted, !done.isEmpty {
                Button {
                    if !openGroups.insert(group).inserted { openGroups.remove(group) }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: expandDone || openGroups.contains(group) ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                        Text("\(done.count) completed").font(.system(size: 11, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 13)
                    .frame(height: 33)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(expandDone)
                if expandDone || openGroups.contains(group) {
                    ForEach(done) { item in row(item, displayList: displayList, flattened: flattened, card: card) }
                }
            }
            if open.isEmpty && (!showCompleted || done.isEmpty) && !items.isEmpty {
                Text("No open tasks").font(.system(size: 12)).foregroundStyle(palette.muted).padding(13)
            }
        }
        .modifier(TaskPanel(palette: palette, active: !card && !items.isEmpty))
    }

    private func row(_ item: TaskItem, displayList: Bool, flattened: Bool, card: Bool) -> some View {
        TaskRow(item: item, palette: palette, today: today, displayList: displayList,
                compact: !isSearching && layout == .compact && (destination == .all || currentList != nil),
                flattened: flattened, board: card, canWrite: canWrite) {
            Task { await store.toggleWithCelebration(item.id) }
        } edit: {
            sheet = .task(TaskDraft(item))
        } actions: {
            taskMenu(item)
        }
        .modifier(DragTaskModifier(drag: store.selectedID.map { TaskDrag(accountID: $0, key: item.id) },
                                   enabled: !item.task.isAssigned))
        .dropDestination(for: TaskDrag.self) { payload, _ in
            guard !isSearching, sort == .manual, destination == .all || currentList != nil else { return false }
            return drop(payload) { await store.moveAbove($0, target: item.id) }
        }
        .overlay(alignment: .bottom) {
            if !card { Rectangle().fill(palette.border.opacity(0.72)).frame(height: 1).padding(.horizontal, 12).allowsHitTesting(false) }
        }
        .modifier(TaskPanel(palette: palette, active: card))
    }

    private func groupTitle(_ title: String, count: Int, icon: String, color: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundStyle(color).font(.system(size: 12, weight: .medium))
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Text(count, format: .number).font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.muted)
        }
    }

    private func empty(_ title: String, detail: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: icon).font(.system(size: 14, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(palette.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .panel(palette)
    }

    @ViewBuilder private func listMenu(_ list: TaskList) -> some View {
        Button("Add Task…", systemImage: "plus") { newTask(in: list.id) }.disabled(!canWrite)
        Button("Rename List…", systemImage: "pencil") { sheet = .list(list) }.disabled(!canWrite)
        Divider()
        Button("Delete List…", systemImage: "trash", role: .destructive) {
            deletion = PendingDeletion(title: "Delete “\(list.title)”?",
                                       detail: store.isDemo ? "This deletes the demo list and every task in it." : "This deletes the list and every task in it from Google Tasks.") {
                Task { await store.deleteList(list.id) }
            }
        }
        .disabled(!canWrite)
    }

    @ViewBuilder private func taskMenu(_ item: TaskItem) -> some View {
        Button("Edit Task…", systemImage: "pencil") { sheet = .task(TaskDraft(item)) }
        Button(item.task.isDone ? "Reopen" : "Complete", systemImage: "checkmark.circle") {
            Task { await store.toggleWithCelebration(item.id) }
        }.disabled(!canWrite)
        if !item.task.isAssigned && item.task.hidden != true {
            Button("Add Subtask…", systemImage: "arrow.turn.down.right") { newTask(in: item.list.id, parent: item.task.id) }
                .disabled(!canWrite)
            Menu("Move") {
                ForEach(store.lists) { list in
                    Button(list.id == item.list.id ? "Top of \(list.title)" : list.title) {
                        Task { await store.move(item.id, to: list.id) }
                    }
                }
                let blocked = store.snapshot.descendants(of: item.id).union([item.task.id])
                let parents = store.snapshot.items(in: item.list).filter {
                    !blocked.contains($0.task.id) && !$0.task.isAssigned && $0.task.hidden != true
                }
                if !parents.isEmpty {
                    Menu("Make subtask of") {
                        ForEach(parents) { parent in
                            Button(parent.task.title) {
                                Task { await store.move(item.id, to: item.list.id, parent: parent.task.id) }
                            }
                        }
                    }
                }
            }.disabled(!canWrite)
        }
        if let url = httpURL(item.task.webViewLink) { Link("Open in Google Tasks", destination: url) }
        if let url = httpURL(item.task.assignmentInfo?.linkToTask) { Link("Open Assignment", destination: url) }
        ForEach(Array((item.task.links ?? []).enumerated()), id: \.offset) { _, link in
            if let url = httpURL(link.link) {
                Link(link.description.flatMap { $0.isEmpty ? nil : $0 } ?? "Open Source Link", destination: url)
            }
        }
        Divider()
        Button("Delete Task…", systemImage: "trash", role: .destructive) {
            var detail = store.isDemo ? "This deletes the demo task and its subtasks." : "This deletes the task and its subtasks from Google Tasks."
            if item.task.isAssigned { detail = "Google will also delete the original task in its assigned document or Chat space." }
            deletion = PendingDeletion(title: "Delete “\(item.task.title)”?", detail: detail) {
                Task { await store.delete(item.id) }
            }
        }
        .disabled(!canWrite)
    }

    private func newTask(in list: String? = nil, parent: String? = nil, due: Date? = nil) {
        guard canWrite else { return }
        guard let id = list ?? currentList?.id ?? store.lists.first?.id else {
            if store.account == nil { store.presentSetup = true }
            else if !store.syncing { sheet = .list(nil) }
            return
        }
        let suggestedDate = due ?? (destination == .today && !isSearching ? dateNow : nil)
        sheet = .task(TaskDraft(listID: id, parent: parent, due: suggestedDate))
    }

    private func drop(_ payload: [TaskDrag], operation: @escaping (TaskKey) async -> Void) -> Bool {
        guard canWrite, let drag = payload.first, drag.accountID == store.selectedID else { return false }
        Task { await operation(drag.key) }
        return true
    }

    private func httpURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
}

private struct TaskPanel: ViewModifier {
    let palette: Palette
    let active: Bool

    func body(content: Content) -> some View {
        if active { content.panel(palette, radius: 12) } else { content }
    }
}

private struct DragTaskModifier: ViewModifier {
    let drag: TaskDrag?
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled, let drag { content.draggable(drag) }
        else { content }
    }
}

struct TaskRow<Actions: View>: View {
    let item: TaskItem
    let palette: Palette
    let today: TaskDay
    let displayList: Bool
    let compact: Bool
    let flattened: Bool
    let board: Bool
    let canWrite: Bool
    let toggle: () -> Void
    let edit: () -> Void
    @ViewBuilder let actions: () -> Actions
    @State private var hovered = false

    private var task: GoogleTask { item.task }

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            if !flattened && item.depth > 0 {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(palette.muted.opacity(0.8))
                    .padding(.leading, CGFloat(min(item.depth - 1, 4)) * 11)
                    .accessibilityHidden(true)
            }
            Button(action: toggle) {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(task.isDone || hovered ? palette.accent : palette.muted.opacity(0.85))
                    .frame(width: 22, height: 27)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canWrite)
            .accessibilityLabel((task.isDone ? "Reopen " : "Complete ") + task.title)
            Button(action: edit) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.title.isEmpty ? "Untitled task" : task.title)
                        .font(.system(size: 13, weight: .medium))
                        .strikethrough(task.isDone, color: palette.muted)
                        .foregroundStyle(task.isDone ? palette.muted : palette.ink)
                        .lineLimit(board ? 2 : 1)
                    if !compact && (displayList || (!board && task.notes?.isEmpty == false) || (board && task.dueDay != nil)) {
                        HStack(spacing: 7) {
                            if displayList {
                                Circle().fill(palette.listColor(item.list.id)).frame(width: 5, height: 5)
                                Text(item.list.title).lineLimit(1)
                            }
                            if let notes = task.notes, !notes.isEmpty && !board {
                                Text(notes).lineLimit(1).truncationMode(.tail)
                            }
                            if board, let day = task.dueDay { dateLabel(day) }
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(palette.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens task details")
            if !board, let day = task.dueDay { dateLabel(day) }
            Menu(content: actions) {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(hovered ? palette.accent : palette.muted).frame(width: 18)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Actions for " + task.title)
        }
        .padding(.horizontal, board ? 8 : 12)
        .padding(.vertical, compact ? 2 : 6)
        .frame(minHeight: compact ? 33 : 44)
        .background(hovered ? palette.accentSoft.opacity(0.55) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
        .contextMenu(menuItems: actions)
        .onHover { hovered = $0 }
    }

    private func dateLabel(_ day: TaskDay) -> some View {
        Text(day.label)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(day < today && !task.isDone ? palette.warning : palette.muted)
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(day < today && !task.isDone ? palette.warning.opacity(0.09) : palette.sidebar, in: Capsule())
            .accessibilityLabel("Due " + day.label)
    }
}
