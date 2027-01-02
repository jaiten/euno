import SwiftUI

/// Afterword's visual vocabulary, taken from the app icon: deep oxblood and a burnt-orange corner.
/// Light mode is a white page with cool, neutral grey cards (no cream); dark mode is a warm near-black so the colours still glow.
enum Theme {
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
    // Roles: oxblood (accent) for everything you can tap; ember only for the AI's voice;
    // feeling families only for feelings; neutrals for topics, people and filters.

    /// Things that act: text buttons, links, toggles. Toolbar icons, symbols beside a row and values stay ink. Also the asset catalog's AccentColor.
    static let accent = dynamic(light: 0x8E1B2A, dark: 0xEE8A7A)
    /// Filled primary buttons (record, play, Next): oxblood, lifted in dark mode so it doesn't vanish.
    static let accentFill = dynamic(light: 0x7A1220, dark: 0xB3374A)
    /// The AI's voice, and nothing else: the sparkle, the "THIS WEEK"/"AFTERWORD" eyebrows, the live waveform head.
    static let ember = dynamic(light: 0xB24A23, dark: 0xF0A06A)
    /// The page behind everything.
    static let canvas = dynamic(light: 0xFFFFFF, dark: 0x0E0C0B)
    /// Cards and list rows.
    static let card = dynamic(light: 0xF3F3F5, dark: 0x1D1918)
    /// Fills inside cards: chips, pills, tracks.
    static let well = dynamic(light: 0xE9E9EC, dark: 0x2A2320)
    /// Hairlines and the player track.
    static let line = dynamic(light: 0xE2E2E6, dark: 0x3A302B)
    /// The week card's fill: plain grey in light mode, a warm wash with an ember edge in dark.
    static let heroTop = dynamic(light: 0xF3F3F5, dark: 0x221C1A)
    static let heroBottom = dynamic(light: 0xF3F3F5, dark: 0x2A1E1A)
    static let heroEdge = dynamic(light: 0xF3F3F5, dark: 0x45291F)
    /// Text: a soft neutral black and two neutral greys that stay readable on the cards.
    static let ink = dynamic(light: 0x1C1B1E, dark: 0xF5F1EC)
    static let ink2 = dynamic(light: 0x66656B, dark: 0xA8A19C)
    static let ink3 = dynamic(light: 0x7D7C83, dark: 0x8A837E)
    /// Neutral chips: topics, activities, people.
    static let chipText = dynamic(light: 0x2E2D31, dark: 0xE6E0DA)
    /// Something went wrong (a note couldn't be heard): a muted rust, never the AI's ember.
    static let warning = dynamic(light: 0xA2401F, dark: 0xF3A27F)
    static let warningFill = dynamic(light: 0xFBE9DF, dark: 0x3A2219)
    /// Delete and forget.
    static let destructive = dynamic(light: 0xB3261E, dark: 0xFF8A80)
    /// The oxblood of the icon and the cream paper it sits on: text on filled buttons.
    static let oxblood = Color(UIColor(hex: 0x7A1220))
    static let cream = Color(UIColor(hex: 0xF7E6C4))
    static let onFill = dynamic(light: 0xFFFFFF, dark: 0xFFF3E6)

    /// One colour per kind of feeling. `base` fills bars, tiles and chips; `text` is the readable shade for words.
    enum Palette {
        static let gold = dynamic(light: 0xD9A03A, dark: 0xC8922F)
        static let sage = dynamic(light: 0x5E9C8C, dark: 0x4F8C7D)
        static let dusk = dynamic(light: 0x5F7FAA, dark: 0x56749E)
        static let brick = dynamic(light: 0xB4483A, dark: 0xB5523F)
        static let plum = dynamic(light: 0x86639E, dark: 0x7E6196)
        static let taupe = dynamic(light: 0x96806F, dark: 0x8A7666)
        static let goldText = dynamic(light: 0x8E6414, dark: 0xE8BD6A)
        static let sageText = dynamic(light: 0x3F7668, dark: 0x8CC4B5)
        static let duskText = dynamic(light: 0x4A6690, dark: 0x9DB4D8)
        static let brickText = dynamic(light: 0x9A3A2E, dark: 0xE58A7B)
        static let plumText = dynamic(light: 0x6E4E86, dark: 0xBBA0D2)
        static let taupeText = dynamic(light: 0x6E5C4F, dark: 0xC7B2A1)
    }

    /// The type scale, which grows with the text size set in iOS. New York is only for the journal itself (a note's title,
    /// reflections, questions, the transcript); everything that is interface is SF, like the rest of iOS.
    enum Fonts {
        static let display = Font.system(.largeTitle, weight: .bold)
        static let title = Font.system(.title, weight: .bold)
        static let noteTitle = Font.system(.title, design: .serif, weight: .semibold)
        static let reflection = Font.system(.title2, design: .serif)
        static let question = Font.system(.title3, design: .serif).italic()
        static let rowTitle = Font.system(.headline)
        static let eyebrow = Font.system(.subheadline, weight: .semibold)
    }

    /// The spacing scale, in points.
    enum Space {
        static let margin: CGFloat = 20
        static let section: CGFloat = 32
    }

    /// Neutral ink in navigation bars, and a segmented control that matches the cards.
    static func applyAppearance() {
        let ink = UIColor(Theme.ink)
        let bar = UINavigationBar.appearance()
        bar.tintColor = ink
        bar.largeTitleTextAttributes = [.foregroundColor: ink]
        bar.titleTextAttributes = [.foregroundColor: ink]
        // The week carousel's dots: set before any carousel exists, or the first ones stay white.
        UIPageControl.appearance().currentPageIndicatorTintColor = UIColor(Theme.ink2)
        UIPageControl.appearance().pageIndicatorTintColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x3A302B) : UIColor(hex: 0xD6D6DB) }
        let seg = UISegmentedControl.appearance()
        seg.selectedSegmentTintColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x3A302B) : UIColor(hex: 0xFFFFFF) }
        seg.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x1D1918) : UIColor(hex: 0xEDEDF0) }
        seg.setTitleTextAttributes([.foregroundColor: UIColor(Theme.ink2)], for: .normal)
        seg.setTitleTextAttributes([.foregroundColor: ink, .font: UIFont.systemFont(ofSize: 14, weight: .semibold)], for: .selected)
    }
}

/// A quiet label over a card: "This week", "Today", "Topics". The AI's own are marked by the sparkle beside them.
struct Eyebrow: View {
    let text: String
    var ai = false
    init(_ text: String, ai: Bool = false) { self.text = text; self.ai = ai }
    var body: some View {
        Text(text)
            .font(Theme.Fonts.eyebrow)
            .foregroundStyle(ai ? Theme.ink : Theme.ink2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The same eyebrow as a List section header, without iOS's own styling.
struct SectionLabel: View {
    let text: String
    var ai = false
    init(_ text: String, ai: Bool = false) { self.text = text; self.ai = ai }
    var body: some View {
        HStack(spacing: 6) {
            if ai { Image(systemName: "sparkle").font(.caption.weight(.semibold)).foregroundStyle(Theme.ember) }
            Eyebrow(text, ai: ai)
        }
        .textCase(nil)
    }
}

/// A neutral chip for topics, activities and people. An optional leading glyph says what kind it is.
struct NeutralChip: View {
    let text: String
    var symbol: String?
    var selected = false
    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.caption.weight(.bold)).foregroundStyle(selected ? Theme.onFill : Theme.ink2) }
            Text(text)
        }
        .font(.subheadline.weight(selected ? .semibold : .regular))
        .foregroundStyle(selected ? Theme.onFill : Theme.chipText)
        .padding(.horizontal, 14).frame(minHeight: 34)
        .background(selected ? AnyShapeStyle(Theme.accentFill) : AnyShapeStyle(Theme.well), in: Capsule())
    }
}

/// The filled primary action: oxblood with cream text, full width.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(enabled ? Theme.onFill : Theme.ink3)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(enabled ? AnyShapeStyle(Theme.accentFill) : AnyShapeStyle(Theme.well), in: Capsule())
            .opacity(configuration.isPressed ? 0.9 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

/// More of something, opening beneath what's already there. Its height is worked out for every frame, so a card in a list
/// grows with it and nothing above it moves. (Adding the words all at once has iOS resize the card first and slide
/// everything in it back into place.)
struct Unfold<Content: View>: View {
    let open: Bool
    @ViewBuilder var content: Content
    var body: some View {
        Slice(amount: open ? 1 : 0) { content }
            .clipped()
            .opacity(open ? 1 : 0)
            .allowsHitTesting(open)
            .accessibilityHidden(!open)
    }

    private struct Slice: Layout {
        var amount: CGFloat
        var animatableData: CGFloat { get { amount } set { amount = newValue } }
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let full = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
            return CGSize(width: full.width, height: max(0, full.height * amount))
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil))
        }
    }
}

/// A row that opens in place, with the same quiet arrow as every other row.
struct QuietDisclosure: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { withAnimation(.snappy) { configuration.isExpanded.toggle() } } label: {
            HStack(spacing: 10) {
                configuration.label
                Spacer(minLength: 8)
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink3)
                    .rotationEffect(.degrees(configuration.isExpanded ? 180 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isExpanded ? "Open" : "Closed")
        if configuration.isExpanded { configuration.content }
    }
}

/// A name on the left and its value in grey on the right. Only for plain values: iOS lays switches and pickers out with
/// the same style, so setting it on a whole list would push those out of line.
struct QuietValue: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            configuration.label
            Spacer(minLength: 8)
            configuration.content.foregroundStyle(Theme.ink2).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Every screen's backdrop: warm paper. A tint, when given, washes softly over the top 220 points only.
struct Backdrop: View {
    var tint: Color?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack(alignment: .top) {
            Theme.canvas
            if let tint {
                LinearGradient(colors: [tint.opacity(scheme == .dark ? 0.22 : 0.14), tint.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 280)
            }
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// Warm ink for primary, secondary and tertiary text, and oxblood for anything tappable.
    func afterwordStyle() -> some View {
        foregroundStyle(Theme.ink, Theme.ink2, Theme.ink3).tint(Theme.accent)
    }
    /// Warm canvas behind a List, with warm cards for its rows.
    func afterwordList(tint: Color? = nil, top: CGFloat = 10) -> some View {
        scrollContentBackground(.hidden)
            .contentMargins(.top, top, for: .scrollContent)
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

/// Content scrolling under the floating toolbar and search bar fades into the canvas instead of showing through.
struct EdgeFades: ViewModifier {
    /// Off on screens with a large title, which sits where the top fade would.
    var top = true
    /// Off where something solid is pinned to the bottom.
    var bottom = true
    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { geo in
                VStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: Theme.canvas, location: 0), .init(color: Theme.canvas.opacity(0.97), location: 0.62),
                                           .init(color: Theme.canvas.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: top ? geo.safeAreaInsets.top + 14 : 0)
                    Spacer(minLength: 0)
                    LinearGradient(stops: [.init(color: Theme.canvas.opacity(0), location: 0), .init(color: Theme.canvas.opacity(0.97), location: 0.45),
                                           .init(color: Theme.canvas, location: 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: bottom ? geo.safeAreaInsets.bottom + 40 : 0)
                }
                .ignoresSafeArea()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

extension View {
    func edgeFades(top: Bool = true, bottom: Bool = true) -> some View { modifier(EdgeFades(top: top, bottom: bottom)) }
}

/// A List on Afterword's warm canvas, with every row on a warm card unless the row sets its own background.
struct CardList<Content: View>: View {
    var tint: Color?
    /// Space above the first row. Pages that open with a bare title use 0 and pad the title instead, because the
    /// row's rounded corner clips whatever sits right at its top.
    var top: CGFloat = 10
    @ViewBuilder var content: Content
    var body: some View {
        // Ink is set on the list itself, so toolbar buttons attached outside it keep the app's plain ink.
        List { Group { content }.listRowBackground(Theme.card) }
            .afterwordStyle()
            .disclosureGroupStyle(QuietDisclosure())
            .afterwordList(tint: tint, top: top)
    }
}

/// Draws text with room around it. Slanted serif letters lean past their own edge, and iOS cuts off what sticks out.
@available(iOS 18, *)
private struct RoomyText: TextRenderer {
    var displayPadding: EdgeInsets { EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10) }
    func draw(layout: Text.Layout, in context: inout GraphicsContext) { for line in layout { context.draw(line) } }
}

extension View {
    /// For italic text, so the last letter of a line isn't clipped.
    @ViewBuilder func uncutItalics() -> some View {
        if #available(iOS 18, *) { textRenderer(RoomyText()) } else { self }
    }
}

private struct OneLine: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    let large: Int
    func body(content: Content) -> some View { content.lineLimit(size.isAccessibilitySize ? large : 1) }
}

extension View {
    /// One line, or up to three when the text is set very large, where one line would cut most of it off.
    func oneLine(large: Int = 3) -> some View { modifier(OneLine(large: large)) }
}
