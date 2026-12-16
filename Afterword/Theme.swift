import SwiftUI

/// Afterword's visual vocabulary: system materials and type, one accent colour, SF Symbols for moods.
enum Theme {
    /// Matches the app icon; also the asset catalog's AccentColor.
    static let accent = Color(red: 0.24, green: 0.47, blue: 0.38)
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

/// A compact mood tag: tinted symbol plus label. Suggested moods read "Calm?" in secondary text.
struct MoodBadge: View {
    let mood: Mood
    var suggested = false
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: mood.symbol).foregroundStyle(mood == .unassigned ? Color.secondary : mood.color)
                .imageScale(.small)
            Text(suggested ? "\(mood.label)?" : mood.label)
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
