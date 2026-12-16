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
            Text(now.formatted(.dateTime.weekday(.wide).month(.wide).day()).uppercased())
                .font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary)
            Text(greeting).font(.system(.largeTitle, design: .serif, weight: .semibold))
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowBackground(Color.clear)
        // Clear of the row's rounded corner, which would otherwise clip the date's first letter.
        .padding(.top, 18)
        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 6, trailing: 4))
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
                let color = today.area?.color ?? today.mood.color
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("TODAY YOU FELT").font(.caption2.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary)
                        Text(words).font(.system(.title2, design: .serif, weight: .semibold)).foregroundStyle(color.gradient)
                            .multilineTextAlignment(.leading)
                        let context = ((today.doing ?? []) + (today.with ?? [])).joined(separator: " · ")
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
    var color: Color = .orange
    var body: some View {
        VStack(spacing: 0) {
            Text("\(days)").font(.system(.title3, design: .rounded, weight: .bold)).foregroundStyle(color)
            Text("days").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
        }
        .frame(width: 50, height: 50)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityLabel("\(days)-day streak")
    }
}
