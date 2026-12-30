import AppKit
import Carbon
import SwiftUI

extension Notification.Name {
    static let prismAddTask = Notification.Name("PrismAddTask")
    static let prismFind = Notification.Name("PrismFind")
    static let prismSettings = Notification.Name("PrismSettings")
    static let prismCapture = Notification.Name("PrismCapture")
}

@main
struct PrismApp: App {
    @NSApplicationDelegateAdaptor(PrismNotificationDelegate.self) private var notificationDelegate
    @StateObject private var store = TaskStore(notifications: TaskNotifications(delivery: MacTaskNotificationDelivery()))
    @AppStorage("appearance") private var appearance: Appearance = .system
    @AppStorage("accent") private var accent: Accent = .iris

    var body: some Scene {
        Window("Prism Tasks", id: "workspace") {
            WorkspaceScene(store: store, appearance: appearance, accent: accent)
                .preferredColorScheme(appearance.scheme)
        }
        .defaultSize(width: 1080, height: 730)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Task…") { NotificationCenter.default.post(name: .prismAddTask, object: nil) }
                    .keyboardShortcut("n")
            }
            CommandGroup(after: .newItem) {
                Button("Quick Capture…") { NotificationCenter.default.post(name: .prismCapture, object: nil) }
                    .keyboardShortcut(.space, modifiers: [.control, .shift])
                Button("Sync Google Tasks") { Task { await store.refresh() } }.keyboardShortcut("r")
                    .disabled(store.account == nil || store.isDemo)
            }
            CommandGroup(after: .textEditing) {
                Button("Find Tasks") { NotificationCenter.default.post(name: .prismFind, object: nil) }
                    .keyboardShortcut("f").disabled(store.account == nil)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { NotificationCenter.default.post(name: .prismSettings, object: nil) }
                    .keyboardShortcut(",")
            }
        }

        Window("Quick Capture", id: "capture") {
            WindowCaptureScene(store: store, appearance: appearance, accent: accent)
                .preferredColorScheme(appearance.scheme)
        }
        .windowResizability(.contentSize)
        .commandsRemoved()

        MenuBarExtra("Prism Tasks", systemImage: "checkmark.diamond") {
            MenuBarContents(store: store, appearance: appearance, accent: accent)
                .preferredColorScheme(appearance.scheme)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct WorkspaceScene: View {
    @ObservedObject var store: TaskStore
    let appearance: Appearance
    let accent: Accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @AppStorage("capture-shortcut") private var captureShortcut = true
    @AppStorage("local-cli") private var localCLI = true

    var body: some View {
        WorkspaceView(store: store, palette: Palette(dark: (appearance.scheme ?? colorScheme) == .dark, style: accent))
            .modifier(CompletionCelebration(store: store))
            .onReceive(NotificationCenter.default.publisher(for: .prismCapture)) { _ in showCapture() }
            .onChange(of: localCLI, initial: true) { _, enabled in
                store.configureCLI(enabled: enabled)
            }
            .onChange(of: captureShortcut, initial: true) { _, enabled in
                CaptureShortcut.shared.configure(enabled: enabled, action: showCapture)
            }
    }

    private func showCapture() {
        NSApp.activate()
        openWindow(id: "capture")
    }
}

private struct WindowCaptureScene: View {
    @ObservedObject var store: TaskStore
    let appearance: Appearance
    let accent: Accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        CaptureView(store: store, palette: Palette(dark: (appearance.scheme ?? colorScheme) == .dark, style: accent)) {
            NSApp.activate()
            openWindow(id: "workspace")
        }
    }
}

private struct MenuBarContents: View {
    @ObservedObject var store: TaskStore
    let appearance: Appearance
    let accent: Accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    private var palette: Palette { Palette(dark: (appearance.scheme ?? colorScheme) == .dark, style: accent) }
    private var openToday: [TaskItem] {
        let today = TaskDay(.now)
        return store.lists.flatMap { store.snapshot.items(in: $0) }.filter { item in
            guard let due = item.task.dueDay else { return false }
            return !item.task.isDone && due <= today
        }.sorted { ($0.task.dueDay?.key ?? "") < ($1.task.dueDay?.key ?? "") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                PrismMark(size: 27)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Today").font(.system(size: 17, weight: .semibold))
                    Text(store.account?.email ?? "Prism Tasks").font(.caption).foregroundStyle(palette.muted)
                }
                Spacer()
                GlyphButton(icon: "arrow.up.right.square", help: "Open Prism Tasks", palette: palette) { open("workspace") }
            }
            Divider()
            let upcoming = openToday
            if store.account == nil {
                Text("Connect a Google account in Prism Tasks.").foregroundStyle(palette.muted)
                    .font(.system(size: 12))
            } else if upcoming.isEmpty {
                Text(store.syncing ? "Syncing tasks…" : "You’re caught up for today.")
                    .foregroundStyle(palette.muted).font(.system(size: 12))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(upcoming) { item in
                            Button {
                                Task { await store.toggleWithCelebration(item.id) }
                            } label: {
                                Label(item.task.title, systemImage: "circle")
                                    .font(.system(size: 12))
                                    .foregroundStyle(item.task.dueDay == TaskDay(.now) ? palette.ink : palette.warning)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .disabled(store.saving || store.needsReconnect)
                            .accessibilityLabel("Complete " + item.task.title)
                        }
                    }
                }
                .frame(height: min(CGFloat(upcoming.count * 34), 190))
            }
            Divider()
            HStack {
                Button("Quick Capture", systemImage: "plus") { open("capture") }.buttonStyle(.borderedProminent)
                Spacer()
                Button("Open App") { open("workspace") }
            }
        }
        .padding(15)
        .frame(width: 300)
        .background(palette.canvas)
        .foregroundStyle(palette.ink)
        .tint(palette.accent)
        .modifier(CompletionCelebration(store: store))
        .task { store.start(); await store.refresh(quiet: true) }
    }

    private func open(_ id: String) {
        dismiss()
        NSApp.activate()
        openWindow(id: id)
    }
}

struct PrismMark: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "PrismMark", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: "checkmark.diamond.fill").resizable().scaledToFit().foregroundStyle(.purple)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

@MainActor
final class CaptureShortcut {
    static let shared = CaptureShortcut()
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var action: (() -> Void)?
    var registered: Bool { hotKey != nil }

    func configure(enabled: Bool, action: @escaping () -> Void) {
        if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
        if let handler { RemoveEventHandler(handler); self.handler = nil }
        self.action = enabled ? action : nil
        guard enabled else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr, key.signature == 0x50524953, key.id == 1 else { return OSStatus(eventNotHandledErr) }
            Task { @MainActor in CaptureShortcut.shared.action?() }
            return noErr
        }, 1, &type, nil, &handler)
        guard status == noErr else { return }
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | shiftKey),
                            EventHotKeyID(signature: 0x50524953, id: 1), GetApplicationEventTarget(), 0, &hotKey)
    }
}
