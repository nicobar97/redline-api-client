import SwiftUI

/// Redline design system — macOS-native, Liquid Glass (macOS 26+).
///
/// Principles:
/// - Glass is a *functional* material: toolbars, sidebars, floating bars and
///   inspectors. Content sits on the standard window background.
/// - One spacing scale everywhere; no ad-hoc paddings.
/// - Semantic colors only; light/dark both correct by construction.
enum DS {
    /// Between stacked lines of text in one row (a path over its summary).
    static let space0: CGFloat = 2
    /// 4-point base scale.
    static let space1: CGFloat = 4
    static let space2: CGFloat = 8
    static let space3: CGFloat = 12
    static let space4: CGFloat = 16
    static let space5: CGFloat = 24
    static let space6: CGFloat = 32

    static let cornerSmall: CGFloat = 6
    static let cornerMedium: CGFloat = 10
    static let cornerLarge: CGFloat = 14

    /// Horizontal gutter for detail content.
    static let gutter: CGFloat = space4
    /// Narrowest the detail column gets; the request editor's six-tab picker needs
    /// ~580 pt. The column states this floor itself because the editor's
    /// `VSplitView` reports a minimum about 300 pt wider than its content needs.
    static let detailMinWidth: CGFloat = 600
    /// Vertical rhythm between sections.
    static let sectionSpacing: CGFloat = space4
    /// Content margin of sheets and popovers' main panels (macOS uses 20 pt).
    static let sheetPadding: CGFloat = 20

    static func methodColor(_ method: String) -> Color {
        switch method.uppercased() {
        case "GET": return .blue
        case "POST": return .green
        case "PUT", "PATCH": return .orange
        case "DELETE": return .red
        case "HEAD", "OPTIONS": return .purple
        case "QUERY": return .teal
        default: return .secondary
        }
    }

    static func statusColor(_ code: Int) -> Color {
        switch code {
        case 200..<300: return .green
        case 300..<400: return .blue
        case 400..<500: return .orange
        case 0: return .secondary
        default: return .red
        }
    }
}

extension View {
    /// Liquid Glass panel where available; regular material before macOS 26.
    /// `interactive` adds the OS glass touch/hover feedback.
    @ViewBuilder
    func glassPanel(cornerRadius: CGFloat = DS.cornerLarge, interactive: Bool = true) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular,
                             in: .rect(cornerRadius: cornerRadius))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }

    /// Safari-style tab bubble: a Liquid Glass capsule, tinted with the accent when
    /// active. Before macOS 26, a soft capsule fill.
    func tabBubble(active: Bool) -> some View {
        modifier(TabBubble(active: active))
    }

    /// Grouped content card: consistent padding in a grouped-form box. Content is
    /// not glass: glass is for bars and controls floating over content.
    func contentCard() -> some View {
        self
            .padding(DS.space3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .groupedBox()
    }

    /// A label pill (method, badge, count) in Liquid Glass tinted with `color`; a
    /// soft capsule fill before macOS 26.
    @ViewBuilder
    func glassPill(_ color: Color, opacity: Double) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.tint(color.opacity(opacity)), in: .capsule)
        } else {
            self.background(color.opacity(opacity), in: Capsule())
        }
    }

    /// The box of a grouped macOS form: a quiet fill and a hairline border, not
    /// glass (glass is for bars and controls that float over content).
    func groupedBox(cornerRadius: CGFloat = DS.cornerMedium) -> some View {
        self
            .background(.quinary, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.quaternary, lineWidth: 0.5))
    }

    /// Section header style used across detail surfaces.
    func sectionHeader() -> some View {
        self
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(nil)
    }
}

private struct TabBubble: ViewModifier {
    @Environment(\.accent) private var accent
    let active: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        // The accent tint fades in on the newly active tab and out on the old one
        // (at the Animations speed in Settings).
        if #available(macOS 26.0, *) {
            content.glassEffect(active ? .regular.tint(accent.opacity(0.35)).interactive()
                                       : .regular.interactive(),
                                in: .capsule)
                .motion(value: active)
        } else {
            content.background(active ? accent.opacity(0.2) : Color.primary.opacity(0.06),
                               in: Capsule())
                .motion(value: active)
        }
    }
}

/// A tab bar in Liquid Glass: one glass capsule holding the tabs, with a soft accent
/// pill that slides to the selected one (in the manner of the macOS 26 segmented
/// look in toolbars). Before macOS 26, a standard segmented picker.
/// Second-level tabs under a `GlassTabBar` (the response's Body | Headers):
/// plain text with an accent underline that slides to the selection, so it
/// reads as part of the section above, not as a second switch.
struct SubTabBar<Tab: Hashable & Identifiable>: View {
    @Environment(\.accent) private var accent
    @Binding var selection: Tab
    let tabs: [Tab]
    let title: (Tab) -> String
    @Namespace private var underline

    var body: some View {
        HStack(spacing: DS.space4) {
            ForEach(tabs) { tab in
                let selected = tab == selection
                Button {
                    withMotion { selection = tab }
                } label: {
                    Text(title(tab))
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .padding(.vertical, 3)
                        .overlay(alignment: .bottom) {
                            if selected {
                                Capsule()
                                    .fill(accent)
                                    .frame(height: 2)
                                    .offset(y: 3)
                                    .matchedGeometryEffect(id: "underline", in: underline)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize()
    }
}

struct GlassTabBar<Tab: Hashable & Identifiable>: View {
    @Environment(\.accent) private var accent
    @Binding var selection: Tab
    let tabs: [Tab]
    let title: (Tab) -> String
    @Namespace private var pill

    var body: some View {
        if #available(macOS 26.0, *) {
            HStack(spacing: 0) {
                ForEach(tabs) { tab in
                    let selected = tab == selection
                    Button {
                        withMotion { selection = tab }
                    } label: {
                        Text(title(tab))
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                            .padding(.horizontal, DS.space3)
                            .padding(.vertical, 5)
                            .background {
                                if selected {
                                    Capsule()
                                        .fill(accent.opacity(0.28))
                                        .matchedGeometryEffect(id: "pill", in: pill)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3)
            .glassEffect(.regular, in: .capsule)
            .fixedSize()
        } else {
            Picker("", selection: $selection) {
                ForEach(tabs) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

extension View {
    /// The system glass button style on macOS 26 (`prominent`: tinted with the
    /// accent, for the main action); bordered before.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        // Capsules, like the tabs and pills (the default shape is a rounded rectangle).
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent).buttonBorderShape(.capsule)
            } else {
                self.buttonStyle(.glass).buttonBorderShape(.capsule)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            } else {
                self.buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }
}

/// Groups glass shapes so neighbouring bubbles blend and morph together
/// (`GlassEffectContainer` on macOS 26; a plain container before).
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = DS.space1
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}

extension EnvironmentValues {
    /// The app accent the user picked (Settings ▸ Appearance). Read this, or use the
    /// `.tint` shape style, never `Color.accentColor`: that is the *system* accent
    /// (blue by default) and ignores the app's choice.
    @Entry var accent: Color = AppAccent.standard.color
}

extension View {
    /// Applies the app accent to a window's content: `.tint` for standard controls,
    /// `\.accent` for the design system's own glass, pills and highlights.
    func appAccent(_ color: Color) -> some View {
        tint(color).environment(\.accent, color)
    }
}

/// App accent choices (Settings ▸ Appearance). One accent at a time, applied with
/// `appAccent(_:)` at each scene root.
enum AppAccent: String, CaseIterable, Identifiable {
    case red, blue, purple, pink, orange, green, graphite
    /// Redline's own color: the default, and first in the picker.
    static let standard = AppAccent.red
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    /// System accent colors (NSColor) carry calibrated light/dark and pressed
    /// variants, so prominent buttons render natively in both appearances.
    var color: Color {
        switch self {
        case .blue: return Color(nsColor: .systemBlue)
        case .purple: return Color(nsColor: .systemPurple)
        case .pink: return Color(nsColor: .systemPink)
        case .red: return Color(nsColor: .systemRed)
        case .orange: return Color(nsColor: .systemOrange)
        case .green: return Color(nsColor: .systemGreen)
        case .graphite: return Color(nsColor: .systemGray)
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

extension View {
    /// Windows and sheets open calm: no focus ring, no blinking cursor.
    func noInitialFocus() -> some View {
        self.task { NSApp.keyWindow?.makeFirstResponder(nil) }
    }
}

/// Monospaced data text with selection enabled — the default for contract data.
struct MonoText: View {
    let text: String
    var size: CGFloat = 11
    var secondary = false

    init(_ text: String, size: CGFloat = 11, secondary: Bool = false) {
        self.text = text
        self.size = size
        self.secondary = secondary
    }

    var body: some View {
        Text(text)
            .font(.system(size: size, design: .monospaced))
            .foregroundStyle(secondary ? .secondary : .primary)
            .textSelection(.enabled)
    }
}

/// Solid method-colored pill with white text. `selectable` adds a dropdown chevron;
/// `compact` is the smaller variant shown beside the editable URL.
/// A sidebar-sized method bubble: the method's color as a soft tint behind its
/// name. On a selected (prominent) row it turns white so it stays readable.
struct MethodBubble: View {
    let method: String
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let color = DS.methodColor(method)
        let selected = prominence == .increased
        Text(method.uppercased())
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(selected ? Color.white : color)
            .padding(.horizontal, 5)
            .padding(.vertical, DS.space0)
            .glassPill(selected ? Color.white : color, opacity: selected ? 0.22 : 0.25)
    }
}

/// A count in a small capsule (folder sizes in the sidebar).
struct CountBubble: View {
    let count: Int
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Text("\(count)")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(prominence == .increased ? Color.white : Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .glassPill(prominence == .increased ? Color.white : Color.gray, opacity: prominence == .increased ? 0.22 : 0.18)
    }
}

struct MethodPill: View {
    let method: String
    var selectable = false
    var compact = false

    var body: some View {
        HStack(spacing: DS.space1) {
            Text(method.uppercased())
                .font(.system(size: compact ? 9 : 11, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
            if selectable {
                Image(systemName: "chevron.down")
                    .font(.system(size: compact ? 7 : 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(.horizontal, compact ? DS.space2 : DS.space3)
        .padding(.vertical, compact ? 2 : 4)
        .glassPill(DS.methodColor(method), opacity: 0.8)
    }
}

/// Small colored capsule badge (methods, statuses, states). Without a color it
/// uses the app accent.
struct Badge: View {
    @Environment(\.accent) private var accent
    let text: String
    let tint: Color?
    var prominent = false

    init(_ text: String, _ color: Color? = nil, prominent: Bool = false) {
        self.text = text
        self.tint = color
        self.prominent = prominent
    }

    private var color: Color { tint ?? accent }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, DS.space2)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .glassPill(color, opacity: prominent ? 0.35 : 0.22)
    }
}

/// Accent dot marking a request with unsaved edits.
struct UnsavedDot: View {
    @Environment(\.accent) private var accent
    var size: CGFloat = 6

    var body: some View {
        Circle()
            .fill(accent)
            .frame(width: size, height: size)
            .help("Unsaved changes")
            .accessibilityLabel("Unsaved changes")
    }
}

/// The general pasteboard, as plain text.
enum Pasteboard {
    @MainActor static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: - Motion

/// `withAnimation` at the user's animation speed (Settings ▸ Appearance ▸
/// Animations): with "Off" or the system's Reduce Motion, the change just happens.
@discardableResult
func withMotion<Result>(_ body: () throws -> Result) rethrows -> Result {
    let speed = MotionSpeed.current
    return try withAnimation(speed.animation(reduceMotion: MotionSpeed.systemReducesMotion), body)
}

extension View {
    /// `.animation(_:value:)` at the user's animation speed, so insertions and
    /// removals driven by `value` play their transitions (or don't, when off).
    func motion<V: Equatable>(value: V) -> some View {
        modifier(MotionModifier(value: value))
    }
}

private struct MotionModifier<V: Equatable>: ViewModifier {
    @AppStorage(PreferenceKey.motion) private var motion = MotionSpeed.standard.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: V

    func body(content: Content) -> some View {
        let speed = MotionSpeed(rawValue: motion) ?? .standard
        content.animation(speed.animation(reduceMotion: reduceMotion), value: value)
    }
}
