import NovrinUI
import SwiftUI
import VaultCore

typealias Settings = VaultCore.Settings
/// The colours of the panes. The window around them keeps the family's colours; the panes are paper in light and dark glass in dark.
struct Skin: Equatable {
    let isLight: Bool
    static let light = Skin(isLight: true), dark = Skin(isLight: false)
    var ink: Color { isLight ? Tone.ink : .white }
    var soft: Color { isLight ? Tone.inkSecondary : .white.opacity(0.78) }
    var faint: Color { isLight ? Tone.ink.opacity(0.1) : .white.opacity(0.15) }
    var alarm: Color { isLight ? Color(hex: 0xA84300) : Tone.warning }
    var good: Color { isLight ? Color(hex: 0x23703A) : Color(hex: 0xB6FF9A) }
    func accent(_ p: Palette) -> Color { isLight ? p.main : p.bright }
}
private struct SkinKey: EnvironmentKey { static let defaultValue = Skin.dark }
extension EnvironmentValues { var skin: Skin { get { self[SkinKey.self] } set { self[SkinKey.self] = newValue } } }

struct Pane<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content
    @Environment(\.skin) private var skin
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(skin.soft).accessibilityAddTraits(.isHeader) }
            content
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .topLeading).foregroundStyle(skin.ink)
        .background { if skin.isLight { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Tone.paper) } else { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(palette.dark.opacity(0.5)).overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.07))).overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Tone.edge)) } }
        .environment(\.colorScheme, skin.isLight ? .light : .dark).tint(skin.accent(palette))
    }
}
struct Note: View {
    let text: String
    @Environment(\.skin) private var skin
    init(_ text: String) { self.text = text }
    var body: some View { Text(verbatim: text).font(.system(size: 12.5)).foregroundStyle(skin.soft).fixedSize(horizontal: false, vertical: true) }
}
struct PaneButton: ViewModifier {
    @Environment(\.skin) private var skin
    func body(content: Self.Content) -> some View { if skin.isLight { content.buttonStyle(PaperButton()) } else { content.buttonStyle(.chip) } }
}
/// The one thing to do next.
struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.palette) private var palette
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).lineLimit(1).foregroundStyle(.white).padding(.horizontal, 16).frame(height: 32)
            .background(configuration.isPressed ? palette.deep : palette.main, in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.35))).opacity(enabled ? 1 : 0.45)
    }
}
/// A small picture as a button, with its name for VoiceOver.
struct IconButton: View {
    let name: String, icon: String
    let action: () -> Void
    @Environment(\.skin) private var skin
    init(_ name: String, _ icon: String, action: @escaping () -> Void) { (self.name, self.icon, self.action) = (name, icon, action) }
    var body: some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(skin.soft).frame(width: 24, height: 24).contentShape(.rect) }
            .buttonStyle(.plain).help(name).accessibilityLabel(name)
    }
}

/// Something that lasts until it is put right, or is dismissed.
struct Banner: View {
    let text: String
    var show: (() -> Void)?
    var dismiss: (() -> Void)?
    @Environment(\.palette) private var palette
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.warning).accessibilityHidden(true)
            Text(verbatim: text).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let show { Button("Show in Finder", action: show).buttonStyle(.chip) }
            if let dismiss { Button("Dismiss", action: dismiss).buttonStyle(.chip) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10).background(palette.dark.opacity(0.65), in: .rect(cornerRadius: 12)).padding(.horizontal, 24)
    }
}
/// Something that is wrong, or to be looked at, right where it belongs.
struct Hint: View {
    let text: String
    var isBad = true
    @Environment(\.skin) private var skin
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: isBad ? "exclamationmark.triangle.fill" : "info.circle").accessibilityHidden(true)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13, weight: .medium)).foregroundStyle(isBad ? skin.alarm : skin.soft)
    }
}

/// The content gets a fixed width. When its height depends on a width that the scroll bar changes, SwiftUI can turn in circles.
struct SteadyScroll<Content: View>: View {
    var most = Double.infinity, side = 24.0
    @ViewBuilder let content: (Double) -> Content
    var body: some View {
        GeometryReader { g in
            let width = min(most, max(100, g.size.width - 2 * side))
            ScrollView { content(width).frame(width: width).padding(.bottom, 24).frame(width: max(100, g.size.width)) }
        }
    }
}
/// A page's heading and its panes.
struct Scroll<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let content: Content
    var body: some View { SteadyScroll(most: 860) { _ in VStack(spacing: 14) { PageHead(title, note: note).padding(.bottom, 4); content } } }
}
/// A labelled setting; the control has the same name for VoiceOver.
struct SettingLine<Control: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let control: Control
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.system(size: 14, weight: .medium))
                if let note { Note(note) }
            }
            Spacer(minLength: 8)
            control
        }
        .frame(minHeight: 34)
    }
}
struct FieldBox: ViewModifier {
    @Environment(\.skin) private var skin
    func body(content: Self.Content) -> some View {
        content.padding(.horizontal, 9).padding(.vertical, 6.5).background(skin.ink.opacity(0.06), in: .rect(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(skin.ink.opacity(0.22)))
    }
}
/// A label over its control.
struct Labelled<Control: View>: View {
    let title: String
    @ViewBuilder let control: Control
    @Environment(\.skin) private var skin
    init(_ title: String, @ViewBuilder control: () -> Control) { (self.title, self.control) = (title, control()) }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(skin.soft).lineLimit(1).accessibilityHidden(true)
            control
        }
    }
}
/// A menu that shows what is chosen.
struct Choice<T: Hashable>: View {
    let title: String, all: [(T, String)], value: T
    let change: (T) -> Void
    init(_ title: String, _ all: [(T, String)], _ value: T, change: @escaping (T) -> Void) { (self.title, self.all, self.value, self.change) = (title, all, value, change) }
    var body: some View {
        Picker(title, selection: Binding { value } set: { if $0 != value { change($0) } }) { ForEach(all, id: \.0) { Text(verbatim: $0.1).tag($0.0) } }
            .labelsHidden().pickerStyle(.menu).accessibilityLabel(title)
    }
}
struct Pill: View {
    let text: String
    var isBad = false
    @Environment(\.skin) private var skin
    var body: some View { let c = isBad ? skin.alarm : skin.soft; Text(verbatim: text).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).foregroundStyle(c).padding(.horizontal, 9).frame(height: 21).background(c.opacity(0.13), in: .capsule).fixedSize() }
}
/// Private text: covered until it is clicked. VoiceOver does not read it while it is covered either.
struct Covered: View {
    let name: String, text: String
    var isMono = false
    @State private var isOpen = false
    @Environment(\.skin) private var skin
    var body: some View {
        Button { isOpen.toggle() } label: {
            Text(verbatim: isOpen ? text : "••••••••").font(.system(size: 13.5, design: isMono ? .monospaced : .default)).lineLimit(isOpen ? nil : 1)
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).help(isOpen ? "Click to cover" : "Click to show").accessibilityLabel(isOpen ? "\(name): \(text)" : "\(name), covered").accessibilityHint(isOpen ? "Covers it" : "Shows it")
    }
}
@MainActor func words(_ d: Day) -> String {
    let f = DateFormatter()
    (f.dateStyle, f.timeStyle, f.timeZone) = (.medium, .none, TimeZone(identifier: "UTC")!)
    return f.string(from: d.noon(in: f.timeZone))
}
func left(_ days: Int) -> String {
    switch days { case ..<(-1): "ran out \(-days) days ago"; case -1: "ran out yesterday"; case 0: "runs out today"; case 1: "runs out tomorrow"; default: "runs out in \(days) days" }
}
func size(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
