import SwiftUI
import UniformTypeIdentifiers

enum Accent: String, CaseIterable, Identifiable {
    case iris = "Iris", lagoon = "Lagoon", amber = "Amber"
    var id: String { rawValue }

    func color(dark: Bool) -> Color {
        switch self {
        case .iris: return dark ? Color(rgb: 0xB6A1FF) : Color(rgb: 0x6246BA)
        case .lagoon: return dark ? Color(rgb: 0x75DECC) : Color(rgb: 0x00766B)
        case .amber: return dark ? Color(rgb: 0xFFC17D) : Color(rgb: 0x99501F)
        }
    }

    var button: Color {
        switch self {
        case .iris: return Color(rgb: 0x6246BA)
        case .lagoon: return Color(rgb: 0x006E63)
        case .amber: return Color(rgb: 0x94461A)
        }
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    var id: String { rawValue }

    var scheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
}

struct Palette {
    let dark: Bool
    var style: Accent = .iris
    var canvas: Color { Color(rgb: dark ? 0x1C1B24 : 0xFAF9FD) }
    var sidebar: Color { Color(rgb: dark ? 0x242230 : 0xF0EDF7) }
    var surface: Color { Color(rgb: dark ? 0x272531 : 0xFFFFFF) }
    var ink: Color { Color(rgb: dark ? 0xF4F0FF : 0x242036) }
    var muted: Color { Color(rgb: dark ? 0xB4ACC6 : 0x655E76) }
    var border: Color { Color(rgb: dark ? 0x3B374B : 0xE6E0EF) }
    var accent: Color { style.color(dark: dark) }
    var accentSoft: Color { accent.opacity(dark ? 0.16 : 0.10) }
    var warning: Color { Color(rgb: dark ? 0xFFA192 : 0xA24438) }
    var success: Color { Color(rgb: dark ? 0x77D9AE : 0x217B58) }

    func listColor(_ id: String) -> Color {
        let options: [UInt32] = dark ? [0xBDA7FF, 0xF4A8B6, 0x80D6D1, 0xF2C18D, 0x9CC8FE]
            : [0x7256C9, 0xA84668, 0x277D76, 0x9A602C, 0x426BAA]
        let index = id.utf8.reduce(0) { ($0 + Int($1)) % options.count }
        return Color(rgb: options[index])
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

extension View {
    func panel(_ palette: Palette, radius: CGFloat = 16) -> some View {
        background(palette.surface, in: RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(palette.border, lineWidth: 1).allowsHitTesting(false) }
    }
}

struct GlyphButton: View {
    var icon: String
    var help: String
    var palette: Palette
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovered ? palette.accent : palette.muted)
                .frame(width: 30, height: 30)
                .background(hovered ? palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct PrimaryButton: View {
    var title: String
    var icon: String
    var palette: Palette
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 15)
                .frame(height: 36)
                .background(palette.style.button.opacity(enabled ? (hover ? 0.86 : 1) : 0.45), in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct TaskDrag: Codable, Transferable {
    let accountID: String
    let key: TaskKey

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "com.prismtasks.task-reference"))
    }
}
