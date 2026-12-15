import SwiftUI

/// Euno's shared look: calm sage and warm cream, rounded type, soft cards.
enum Theme {
    static let sage = Color(red: 0.27, green: 0.42, blue: 0.34)
    static let sageLight = Color(red: 0.86, green: 0.91, blue: 0.86)
    static let cream = Color(red: 0.98, green: 0.96, blue: 0.92)
    static let lilac = Color(red: 0.89, green: 0.87, blue: 0.96)
    static let ink = Color(red: 0.13, green: 0.16, blue: 0.15)

    static func greeting(for date: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        case 17..<22: "Good evening"
        default: "Hello, night owl"
        }
    }
}

/// The soft background behind every main screen, adapting to dark mode.
struct CalmBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        LinearGradient(colors: scheme == .dark
                       ? [Color(red: 0.08, green: 0.11, blue: 0.10), Color(red: 0.11, green: 0.10, blue: 0.14)]
                       : [Theme.cream, Theme.sageLight.opacity(0.55), Theme.lilac.opacity(0.45)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
    }
}

struct CardModifier: ViewModifier {
    var padding: CGFloat = 18
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.05), radius: 12, y: 6)
    }
}

extension View {
    func card(padding: CGFloat = 18) -> some View { modifier(CardModifier(padding: padding)) }
}

struct SectionLabel: View {
    let text: String
    var systemImage: String?
    init(_ text: String, systemImage: String? = nil) { self.text = text; self.systemImage = systemImage }
    var body: some View {
        HStack(spacing: 6) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text.uppercased())
        }
        .font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary)
    }
}

extension Mood {
    var emoji: String {
        switch self {
        case .unassigned: "·"
        case .happy: "😊"
        case .excited: "🤩"
        case .calm: "😌"
        case .sad: "😢"
        case .anxious: "😟"
        case .frustrated: "😤"
        case .mixed: "🌗"
        }
    }
}

struct MoodChip: View {
    let mood: Mood
    var suggested = false
    var body: some View {
        HStack(spacing: 4) {
            Text(mood.emoji).font(.caption)
            Text(suggested ? "\(mood.label)?" : mood.label).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(mood.color.opacity(suggested ? 0.08 : 0.18), in: Capsule())
        .overlay(Capsule().strokeBorder(mood.color.opacity(suggested ? 0.6 : 0), style: StrokeStyle(lineWidth: 1, dash: suggested ? [3, 2] : [])))
        .accessibilityLabel(suggested ? "Suggested mood \(mood.label)" : "Mood \(mood.label)")
    }
}

/// A grid of mood buttons. Tapping the selected mood clears it.
struct MoodPicker: View {
    @Binding var selection: Mood
    var suggestion: Mood?
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(Mood.labeled) { mood in
                let selected = selection == mood
                Button {
                    withAnimation(.snappy) { selection = selected ? .unassigned : mood }
                } label: {
                    VStack(spacing: 4) {
                        Text(mood.emoji).font(.title2)
                        Text(mood.label).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(selected ? mood.color.opacity(0.28) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(selected ? mood.color : suggestion == mood ? mood.color.opacity(0.6) : .clear,
                                      style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: selected ? [] : [4, 3])))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mood.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// A row of chips that wraps onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing; rowHeight = max(rowHeight, size.height); maxX = max(maxX, x - spacing)
        }
        return CGSize(width: maxX, height: y + rowHeight)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing; rowHeight = max(rowHeight, size.height)
        }
    }
}
