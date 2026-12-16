import SwiftUI

/// Afterword's visual vocabulary, taken from the app icon: cream paper, deep oxblood and a burnt-orange corner.
/// Light mode is warm paper, not iOS grey; dark mode is a warm near-black so the colours still glow.
enum Theme {
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
    /// Buttons, links and highlights. Also the asset catalog's AccentColor.
    static let accent = dynamic(light: 0x8E1B2A, dark: 0xEE8A7A)
    /// The icon's folded corner: a warm second colour for small touches.
    static let ember = dynamic(light: 0xC4552B, dark: 0xF0A06A)
    /// The page behind everything.
    static let canvas = dynamic(light: 0xF8F1E4, dark: 0x0E0C0B)
    /// Cards and list rows.
    static let card = dynamic(light: 0xFFFCF7, dark: 0x1D1918)
    /// Fills inside cards: chips, pills, tracks.
    static let well = dynamic(light: 0xF1E7D6, dark: 0x2B2523)
    /// The oxblood of the icon, for the record button in both modes.
    static let oxblood = Color(UIColor(hex: 0x7A1220))
    static let cream = Color(UIColor(hex: 0xF7E6C4))

    /// An earthy palette that sits with cream and oxblood, in place of iOS's bright stock colours.
    /// Each has a lighter version for dark mode.
    enum Palette {
        static let gold = dynamic(light: 0xC9932C, dark: 0xF0C26A)
        static let apricot = dynamic(light: 0xD9733D, dark: 0xF3A271)
        static let sage = dynamic(light: 0x4F8E86, dark: 0x86C3BA)
        static let dusk = dynamic(light: 0x5A7BA3, dark: 0x93B1D8)
        static let plum = dynamic(light: 0x86639E, dark: 0xBBA0D2)
        static let brick = dynamic(light: 0xB4483A, dark: 0xE9806F)
        static let taupe = dynamic(light: 0x96806F, dark: 0xC7B2A1)
        static let rose = dynamic(light: 0xB85A72, dark: 0xE79AAD)
        static let all = [sage, apricot, dusk, rose, gold, plum, brick, taupe]
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Every screen's backdrop: warm paper with a soft glow of colour at the top, so pages feel lit rather than flat.
struct Backdrop: View {
    var tint: Color = Theme.ember
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack(alignment: .top) {
            Theme.canvas
            RadialGradient(colors: [tint.opacity(scheme == .dark ? 0.22 : 0.20), .clear],
                           center: .init(x: 0.15, y: 0), startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Theme.accent.opacity(scheme == .dark ? 0.16 : 0.10), .clear],
                           center: .init(x: 0.95, y: 0.05), startRadius: 0, endRadius: 360)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// Warm canvas behind a List, with warm cards for its rows.
    func afterwordList(tint: Color = Theme.ember) -> some View {
        scrollContentBackground(.hidden)
            .background { Backdrop(tint: tint) }
    }
    /// A row background that follows the screen's card colour.
    func cardRow() -> some View { listRowBackground(Theme.card) }
}

extension Mood {
    var symbol: String {
        switch self {
        case .unassigned: "circle.dashed"
        case .happy: "sun.max.fill"
        case .excited: "star.fill"
        case .calm: "leaf.fill"
        case .sad: "cloud.rain.fill"
        case .anxious: "wind"
        case .frustrated: "flame.fill"
        case .mixed: "circle.lefthalf.filled"
        }
    }
}

/// A compact mood tag: tinted symbol plus label. Moods the AI suggested, and you haven't confirmed, are in softer text.
struct MoodBadge: View {
    let mood: Mood
    var suggested = false
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: mood.symbol).foregroundStyle(mood == .unassigned ? Color.secondary : mood.color)
                .imageScale(.small)
            Text(mood.label)
                .foregroundStyle(suggested ? .secondary : .primary)
        }
        .font(.footnote.weight(.medium))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(suggested ? "Suggested mood, \(mood.label)" : "Mood, \(mood.label)")
    }
}

/// Mood choices as a grid of symbol buttons. Tapping the selected mood clears it.
struct MoodPicker: View {
    @Binding var selection: Mood
    var suggestion: Mood?
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)
    var body: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(Mood.labeled) { mood in
                let selected = selection == mood
                Button {
                    withAnimation(.snappy(duration: 0.2)) { selection = selected ? .unassigned : mood }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: mood.symbol)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(selected ? Color.white : mood.color)
                            .frame(width: 48, height: 48)
                            .background(selected ? AnyShapeStyle(mood.color.gradient) : AnyShapeStyle(Color(.tertiarySystemFill)), in: Circle())
                            .overlay {
                                if suggestion == mood && !selected {
                                    Circle().strokeBorder(mood.color, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                                }
                            }
                        Text(mood.label).font(.caption2.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.selection, trigger: selected)
                .accessibilityLabel(suggestion == mood ? "\(mood.label), suggested" : mood.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
    }
}

/// A prominent capsule button that uses Liquid Glass where the OS has it.
struct ProminentGlassButton: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
        #else
        content.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        #endif
    }
}

extension View {
    func prominentGlass() -> some View { modifier(ProminentGlassButton()) }
}

extension TimeInterval {
    /// "4:05", or "1:02:09" past an hour.
    var clock: String {
        let total = Int(self)
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// A List on Afterword's warm canvas, with every row on a warm card unless the row sets its own background.
struct CardList<Content: View>: View {
    var tint: Color = Theme.ember
    @ViewBuilder var content: Content
    var body: some View {
        List { Group { content }.listRowBackground(Theme.card) }
            .afterwordList(tint: tint)
    }
}
