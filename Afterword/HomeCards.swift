import SwiftUI

/// "Good evening" in the serif used across Afterword's warmer screens, with the date and a one-line nudge.
struct GreetingHeader: View {
    var now = Date()
    var subtitle: String
    private var greeting: String {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        case 17..<22: "Good evening"
        default: "Hello, night owl"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow(now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
            Text(greeting).font(Theme.Fonts.display)
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowBackground(Color.clear)
        // Clear of the row's rounded corner, which would otherwise clip the date's first letter.
        .padding(.top, 22).padding(.bottom, 12).padding(.leading, 2)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .accessibilityElement(children: .combine)
    }
}

/// The check-in, before and after: a tiny mood grid to tap, or today's words in their colour.
struct CheckInCard: View {
    let today: CheckIn?
    let streak: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            if let today, let words = today.feelingText {
                let color = today.area?.textColor ?? today.mood.textColor
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Eyebrow("Today's check-in")
                        (today.coloredFeelingText ?? Text(words.lowercased()).foregroundColor(color))
                            .font(.system(.title2, design: .serif, weight: .semibold))
                            .multilineTextAlignment(.leading)
                        let context = ([today.intensityWord.map { "Felt it \($0 == "quite" ? "quite a bit" : $0 == "very" ? "strongly" : $0)" }].compactMap { $0 }
                                       + CheckIn.Measure.allCases.compactMap { m in today.ratings[m].map { "\(m.label): \(m.levelWords[$0 - 1].lowercased())" } }.prefix(2)).joined(separator: " · ")
                        if !context.isEmpty { Text(context).font(.footnote).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                    if streak > 1 { StreakBadge(days: streak, color: color) }
                }
                .padding(.vertical, 6)
            } else {
                HStack(spacing: 16) {
                    MiniMoodGrid().frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("How are you feeling?").font(.system(.title3, design: .serif, weight: .semibold)).foregroundStyle(.primary)
                        Text(streak > 0 ? "Keep your \(streak)-day streak going." : "Thirty seconds. No recording needed.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 6)
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityLabel(today == nil ? "Check in. How are you feeling?" : "Today's check-in: \(today?.feelingText ?? "")")
    }
}

/// The four check-in colours as a small square, the doorway to the full grid.
struct MiniMoodGrid: View {
    var body: some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            GridRow { cell(.highUnpleasant); cell(.highPleasant) }
            GridRow { cell(.lowUnpleasant); cell(.lowPleasant) }
        }
        .accessibilityHidden(true)
    }
    private func cell(_ area: FeelingArea) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(area.color.gradient)
    }
}

struct StreakBadge: View {
    let days: Int
    var color: Color = Theme.accent
    var body: some View {
        VStack(spacing: 0) {
            Text("\(days)").font(.system(.title3, design: .rounded, weight: .bold)).foregroundStyle(color)
            Text("days").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
        }
        .fixedSize()
        .padding(4)
        .frame(minWidth: 50, minHeight: 50)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityLabel("\(days)-day streak")
    }
}
