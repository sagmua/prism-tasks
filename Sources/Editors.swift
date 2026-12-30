import SwiftUI
import UniformTypeIdentifiers

struct TaskEditor: View {
    @ObservedObject var store: TaskStore
    @State var draft: TaskDraft
    let palette: Palette
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var saving = false
    @State private var saveError: String?
    @State private var reminderDate: Date?
    @State private var showsReminderCalendar = false

    private var heading: String {
        if draft.key != nil { return "Edit Task" }
        return draft.parent == nil ? "New Task" : "New Subtask"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text(heading).font(.system(size: 25, weight: .semibold)).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 6) {
                Text("Title").font(.system(size: 12, weight: .semibold))
                TextField("What needs doing?", text: $draft.title, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(2...13)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .panel(palette, radius: 8)
                    .focused($focused)
                    .accessibilityLabel("Task title")
            }
            if draft.key == nil && draft.parent == nil {
                Picker("List", selection: $draft.listID) {
                    ForEach(store.lists) { list in Text(list.title).tag(list.id) }
                }
            } else if let list = store.lists.first(where: { $0.id == draft.listID }) {
                LabeledContent("List", value: list.title)
            }
            HStack(spacing: 12) {
                Toggle("Due date", isOn: Binding(
                    get: { draft.due != nil },
                    set: { draft.due = $0 ? .now : nil }
                ))
                if draft.due != nil {
                    DatePicker("Due date", selection: Binding(
                        get: { draft.due ?? .now },
                        set: { draft.due = $0 }
                    ), displayedComponents: .date)
                    .labelsHidden()
                    .accessibilityLabel("Due date")
                }
                Spacer()
                TaskDateButton(kind: .reminder, date: $reminderDate, isPresented: $showsReminderCalendar,
                               showLabel: true, palette: palette)
                    .disabled(saving)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Notes").font(.system(size: 12, weight: .semibold))
                TextEditor(text: $draft.notes)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(5)
                    .frame(height: 99)
                    .panel(palette, radius: 8)
                    .disabled(draft.assigned)
                    .accessibilityLabel("Task notes")
                if draft.assigned {
                    Text("Edit assignment notes at their source.").font(.caption).foregroundStyle(palette.muted)
                }
            }
            if draft.title.utf16.count > 1024 || draft.notes.utf16.count > 8192 {
                Text("Google allows up to 1,024 characters in a title and 8,192 in notes.")
                    .font(.caption).foregroundStyle(palette.warning)
            }
            if let saveError {
                Text(saveError).font(.caption).foregroundStyle(palette.warning).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(draft.key == nil ? "Add Task" : "Save", action: save)
                    .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                    .disabled(!draft.valid || saving || store.saving || store.needsReconnect)
            }
        }
        .padding(23)
        .frame(width: 520)
        .onAppear {
            reminderDate = draft.key.flatMap { store.reminderDate(for: $0) }
            focused = true
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard draft.valid, !showsReminderCalendar, !saving, !store.saving, !store.needsReconnect else { return }
        saving = true
        saveError = nil
        let reminder = TaskReminderChange.set(reminderDate.map { TaskDay($0) })
        Task {
            if await store.save(draft, reminder: reminder) { dismiss() }
            else { saveError = store.error ?? "The task could not be saved." }
            saving = false
        }
    }
}

struct ListEditor: View {
    @ObservedObject var store: TaskStore
    let existing: TaskList?
    let palette: Palette
    let didSave: (TaskList) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var title = ""
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "New List" : "Rename List")
                .font(.system(size: 23, weight: .semibold)).accessibilityAddTraits(.isHeader)
            TextField("List name", text: $title)
                .textFieldStyle(.roundedBorder).focused($focused)
                .accessibilityLabel("List name").onSubmit(save)
            if let message { Text(message).font(.caption).foregroundStyle(palette.warning).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(existing == nil ? "Create List" : "Save", action: save)
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(!valid || saving || store.saving || store.needsReconnect)
            }
        }
        .padding(22).frame(width: 360)
        .onAppear { title = existing?.title ?? ""; focused = true }
        .interactiveDismissDisabled(saving)
    }

    private var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.utf16.count <= 1024
    }

    private func save() {
        guard valid, !saving, !store.saving, !store.needsReconnect else { return }
        saving = true
        Task {
            if let updated = await store.saveList(title: title, id: existing?.id) {
                didSave(updated)
                dismiss()
            } else {
                message = store.error ?? "The list could not be saved."
            }
            saving = false
        }
    }
}

struct GoogleSetupView: View {
    @ObservedObject var store: TaskStore
    let palette: Palette
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Set up Google access", systemImage: "person.badge.key")
                .font(.system(size: 23, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if store.usesReleaseClient {
                Text("Sign in to the Google account you use for Tasks and approve access in your browser.")
                    .foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Use your own Google Cloud Desktop OAuth client. Choose Personal mode for one Google account, or configure a client that allows all the accounts you want to connect.")
                    .foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 9) {
                    Link("Set up Personal mode", destination: URL(string: "https://console.cloud.google.com/auth/overview/personal")!)
                    Link("Configure access for multiple accounts", destination: URL(string: "https://console.cloud.google.com/auth/overview")!)
                    Link("Enable the Google Tasks API for your project", destination: URL(string: "https://console.cloud.google.com/apis/library/tasks.googleapis.com")!)
                }
                .font(.system(size: 13))
                Text("Download the Desktop app client JSON and import it below. After signing in, use the account menu to add any other accounts your client allows.")
                    .font(.callout).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
                if store.hasConfiguration {
                    Label("OAuth client configured", systemImage: "checkmark.circle.fill").foregroundStyle(palette.success)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(palette.warning).textSelection(.enabled) }
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if !store.usesReleaseClient {
                    Button(store.hasConfiguration ? "Change Client…" : "Import Client JSON…") { importing = true }
                }
                Button("Continue to Google") { dismiss(); store.signIn() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(!store.hasConfiguration)
            }
        }
        .padding(24)
        .frame(width: 520)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                try store.importClient(result.get())
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct PreferencesView: View {
    @ObservedObject var store: TaskStore
    let palette: Palette
    let configure: () -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance: Appearance = .system
    @AppStorage("accent") private var accent: Accent = .iris
    @AppStorage("capture-shortcut") private var captureShortcut = true
    @AppStorage("local-cli") private var localCLI = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Settings").font(.system(size: 23, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Picker("Appearance", selection: $appearance) {
                ForEach(Appearance.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Accent", selection: $accent) {
                ForEach(Accent.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Global Quick Capture (⌃⇧Space)", isOn: $captureShortcut)
            if captureShortcut, !CaptureShortcut.shared.registered {
                Text("The shortcut is unavailable. You can still open Quick Capture from the menu bar.")
                    .font(.caption).foregroundStyle(palette.muted)
            }
            Toggle("Allow the local Prism CLI", isOn: $localCLI)
            if let issue = store.cliIssue {
                Text(issue).font(.caption).foregroundStyle(palette.warning)
            } else {
                Text("Programs running as this Mac user can read and change tasks through the CLI.")
                    .font(.caption).foregroundStyle(palette.muted)
            }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Task Notifications").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if store.notificationPermission == .undetermined {
                        Button("Enable…") { Task { await store.refreshNotificationPermission(userRequested: true) } }
                    }
                }
                if store.notificationPermission == .denied {
                    Text("Allow notifications for Prism Tasks in System Settings → Notifications.")
                        .font(.caption).foregroundStyle(palette.warning)
                } else {
                    Text("Due dates and extra reminders notify at 9:00 AM on this Mac.")
                        .font(.caption).foregroundStyle(palette.muted)
                }
            }
            Divider()
            HStack {
                Group {
                    if store.usesReleaseClient {
                        Text("Google sign-in is ready")
                    } else {
                        Text(store.hasConfiguration ? "Google client configured" : "Google client required")
                    }
                }
                .font(.system(size: 12)).foregroundStyle(palette.muted)
                Spacer()
                Button(store.usesReleaseClient ? "Google Sign-In…" : "Google Setup…", action: configure)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 410)
    }
}

struct CaptureView: View {
    @ObservedObject var store: TaskStore
    let palette: Palette
    let openWorkspace: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var selection = ""
    @State private var message: String?
    @State private var saving = false
    @State private var dueDate: Date?
    @State private var reminderDate: Date?
    @State private var openCalendar: TaskDateButton.Kind?
    @FocusState private var focused: Bool

    private var title: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var targetList: String { store.lists.contains { $0.id == selection } ? selection : store.lists.first?.id ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 9) {
                PrismMark(size: 28)
                Text("Quick Capture").font(.system(size: 21, weight: .semibold)).accessibilityAddTraits(.isHeader)
            }
            if store.lists.isEmpty || store.needsReconnect {
                Text(store.needsReconnect ? "Reconnect your Google account to add tasks." : "Open Prism Tasks and connect an account with a task list.")
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(palette.muted)
                Button("Open Prism Tasks") { openWorkspace(); dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                TextField("What needs doing?", text: $text)
                    .font(.system(size: 16)).textFieldStyle(.roundedBorder)
                    .focused($focused).accessibilityLabel("Quick task title").onSubmit(save)
                HStack {
                    Picker("List", selection: Binding(get: { targetList }, set: { selection = $0 })) {
                        ForEach(store.lists) { Text($0.title).tag($0.id) }
                    }
                    .frame(maxWidth: 222, alignment: .leading)
                    Spacer(minLength: 8)
                    TaskDateButton(kind: .due, date: $dueDate, isPresented: calendarBinding(.due), palette: palette)
                        .disabled(saving)
                }
                HStack {
                    if let account = store.account {
                        Text(account.email).font(.caption).foregroundStyle(palette.muted).lineLimit(1)
                    }
                    Spacer()
                    TaskDateButton(kind: .reminder, date: $reminderDate, isPresented: calendarBinding(.reminder),
                                   showLabel: true, palette: palette)
                        .disabled(saving)
                }
                if let message { Text(message).font(.caption).foregroundStyle(palette.warning) }
                HStack {
                    Spacer()
                    Button("Cancel", action: closeCapture).keyboardShortcut(.cancelAction).disabled(saving)
                    Button("Add Task", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .disabled(title.isEmpty || title.utf16.count > 1024 || saving || store.saving)
                }
            }
        }
        .padding(22)
        .frame(width: 420)
        .background(palette.canvas)
        .foregroundStyle(palette.ink)
        .tint(palette.accent)
        .onAppear { focused = true; store.start() }
        .onChange(of: store.selectedID) { _, _ in selection = ""; message = nil }
        .onExitCommand {
            if openCalendar != nil { openCalendar = nil }
            else { closeCapture() }
        }
        .interactiveDismissDisabled(saving)
    }

    private func calendarBinding(_ kind: TaskDateButton.Kind) -> Binding<Bool> {
        Binding(get: { openCalendar == kind }, set: { presented in
            if presented { openCalendar = kind }
            else if openCalendar == kind {
                openCalendar = nil
                focused = true
            }
        })
    }

    private func closeCapture() {
        guard !saving else { return }
        dueDate = nil
        reminderDate = nil
        openCalendar = nil
        dismiss()
    }

    private func save() {
        guard openCalendar == nil else { return }
        let draft = TaskDraft(listID: targetList, title: title, due: dueDate)
        guard draft.valid, !targetList.isEmpty, !saving, !store.saving else { return }
        saving = true
        let reminder = TaskReminderChange.set(reminderDate.map { TaskDay($0) })
        Task {
            if await store.save(draft, reminder: reminder) {
                text = ""
                message = nil
                saving = false
                closeCapture()
            } else {
                message = store.error ?? "The task could not be saved."
                saving = false
            }
        }
    }
}


private struct TaskDateButton: View {
    enum Kind: Equatable {
        case due, reminder

        var label: String { self == .due ? "Due date" : "Reminder date" }
        var icon: String { self == .due ? "calendar" : "bell" }
    }

    let kind: Kind
    @Binding var date: Date?
    @Binding var isPresented: Bool
    var showLabel = false
    let palette: Palette
    @State private var selection = Date.now

    private var today: Date { Calendar.current.startOfDay(for: .now) }

    var body: some View {
        Button {
            selection = date ?? .now
            if kind == .reminder { selection = max(selection, today) }
            isPresented = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: kind.icon)
                if let date {
                    Text(date, format: .dateTime.month(.abbreviated).day().year()).lineLimit(1)
                } else if showLabel {
                    Text("Reminder…")
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(date == nil ? palette.muted : palette.accent)
            .padding(.horizontal, 9)
            .frame(height: 27)
            .background(date == nil ? palette.sidebar : palette.accentSoft, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(date == nil ? "Set a " + kind.label.lowercased() : "Change the " + kind.label.lowercased())
        .accessibilityLabel(kind.label)
        .accessibilityValue(date?.formatted(date: .complete, time: .omitted) ?? "None")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Group {
                    if kind == .reminder {
                        DatePicker("Choose reminder date", selection: $selection, in: today..., displayedComponents: .date)
                    } else {
                        DatePicker("Choose due date", selection: $selection, displayedComponents: .date)
                    }
                }
                .datePickerStyle(.graphical)
                .labelsHidden()
                .accessibilityLabel("Choose " + kind.label.lowercased())
                if kind == .reminder {
                    Text("9:00 AM on this Mac")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                }
                HStack(spacing: 10) {
                    if date != nil {
                        Button("Clear") {
                            date = nil
                            isPresented = false
                        }
                        .help("Remove the " + kind.label.lowercased())
                    }
                    Spacer()
                    Button("Cancel") { isPresented = false }
                    Button("Done") {
                        date = selection
                        isPresented = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(kind == .reminder && selection < today)
                }
            }
            .padding(12)
            .frame(width: 290)
            .tint(palette.accent)
        }
    }
}
