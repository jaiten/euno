import SwiftUI

extension MoodScale {
    static func color(_ score: Int) -> Color {
        switch score {
        case 1: Color(red: 0.42, green: 0.45, blue: 0.62)
        case 2: Color(red: 0.36, green: 0.56, blue: 0.72)
        case 3: Color(red: 0.40, green: 0.62, blue: 0.58)
        case 4: Color(red: 0.55, green: 0.68, blue: 0.36)
        default: Color(red: 0.90, green: 0.62, blue: 0.24)
        }
    }
    static func label(_ score: Int) -> String { labels[score] ?? "" }
    static func symbol(_ score: Int) -> String { symbols[score] ?? "circle" }
    static func symbol(average: Double) -> String { symbol(Int(average.rounded())) }
}

/// A small mood badge: symbol in its colour.
struct MoodBadge: View {
    let score: Double
    var body: some View {
        let rounded = Int(score.rounded())
        Image(systemName: MoodScale.symbol(rounded))
            .foregroundStyle(MoodScale.color(rounded))
            .accessibilityLabel("Mood \(String(format: "%.1f", score)) of 5, \(MoodScale.label(rounded))")
    }
}

/// Five large buttons, 1–5. The main mood signal in Euno.
struct MoodPicker: View {
    @Binding var score: Int?
    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...5, id: \.self) { value in
                Button {
                    score = value
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: MoodScale.symbol(value)).font(.title2)
                        Text(MoodScale.label(value)).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .foregroundStyle(score == value ? Color.white : MoodScale.color(value))
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(score == value ? MoodScale.color(value) : MoodScale.color(value).opacity(0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(value), \(MoodScale.label(value))")
                .accessibilityAddTraits(score == value ? .isSelected : [])
            }
        }
    }
}

/// Text with search matches (wrapped in « ») shown in bold.
struct SnippetText: View {
    let snippet: String
    var body: some View {
        Text(Self.attributed(snippet))
    }

    static func attributed(_ snippet: String) -> AttributedString {
        var result = AttributedString()
        var bold = false
        var current = ""
        func flush() {
            var piece = AttributedString(current)
            if bold { piece.font = .body.bold(); piece.foregroundColor = .primary }
            result += piece
            current = ""
        }
        for character in snippet {
            if character == "«" { flush(); bold = true } else if character == "»" { flush(); bold = false } else { current.append(character) }
        }
        flush()
        return result
    }
}

/// A rounded tag.
struct Chip: View {
    let text: String
    var systemImage: String?
    var tint: Color = .accentColor
    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text)
        }
        .font(.subheadline)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(tint.opacity(0.12)))
        .foregroundStyle(tint)
    }
}

/// Wraps chips onto as many lines as needed.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { y += row + spacing; x = 0; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// Crisis lines and the person's own safety plan. Shown first whenever self-harm comes up.
struct SupportCard: View {
    @EnvironmentObject private var library: LibraryStore
    var compact = false
    @State private var plan = SafetyPlan()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("You don't have to go through this alone", systemImage: "heart.circle.fill")
                .font(.headline).foregroundStyle(.pink)
            HStack(spacing: 10) {
                Link(destination: URL(string: "tel:988")!) { Label("Call 988", systemImage: "phone.fill").frame(maxWidth: .infinity) }
                Link(destination: URL(string: "sms:988")!) { Label("Text 988", systemImage: "message.fill").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.borderedProminent).tint(.pink)
            Text("988 is the Suicide Crisis Helpline in Canada and the Suicide & Crisis Lifeline in the US. If you are in danger now, call 911 or your local emergency number.")
                .font(.footnote).foregroundStyle(.secondary)
            if !compact, !plan.isEmpty {
                Divider()
                Text("Your safety plan").font(.subheadline.weight(.semibold))
                planLine("Things that help", plan.copingSteps)
                planLine("People to reach out to", plan.peopleToContact)
                planLine("Professionals", plan.professionals)
                planLine("Safe places", plan.safePlaces)
            }
            NavigationLink { SafetyPlanView() } label: {
                Text(plan.isEmpty ? "Make a safety plan" : "Open my safety plan").font(.subheadline)
            }
        }
        .padding(.vertical, 6)
        .onAppear { plan = (try? library.journal?.safetyPlan()) ?? SafetyPlan() }
    }

    @ViewBuilder private func planLine(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(text).font(.subheadline)
            }
        }
    }
}

extension DayKey {
    /// "Mon 2 Mar 2026" style, for display.
    static func display(_ day: String, style: Date.FormatStyle = .dateTime.weekday(.abbreviated).day().month(.abbreviated).year()) -> String {
        guard let date = date(day) else { return day }
        return date.formatted(style)
    }
}

extension DayRange {
    var displayLabel: String {
        switch (from, to) {
        case (nil, nil): "All time"
        case let (f?, nil): "Since \(DayKey.display(f))"
        case let (nil, t?): "Until \(DayKey.display(t))"
        case let (f?, t?): f == t ? DayKey.display(f) : "\(DayKey.display(f, style: .dateTime.day().month(.abbreviated))) – \(DayKey.display(t))"
        }
    }
}
