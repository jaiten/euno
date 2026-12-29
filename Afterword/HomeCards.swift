import SwiftUI

/// "Good evening" as Home's large title, with the date and a one-line nudge.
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
        VStack(alignment: .leading, spacing: 2) {
            Text(now.formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text(greeting).font(Theme.Fonts.display)
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary).padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowBackground(Color.clear)
        // Clear of the row's rounded corner, which would otherwise clip the date's first letter.
        .padding(.top, 14).padding(.bottom, 14).padding(.leading, 2)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .accessibilityElement(children: .combine)
    }
}

/// The four kinds of feeling as coloured chips, the same colours as the check-in. One tap filters, another clears it.
struct FeelingFilter: View {
    @Binding var selection: FeelingArea?
    let count: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selection.map { "\($0.plainName) notes" } ?? "All notes").font(Theme.Fonts.display)
                    .contentTransition(.opacity)
                Text("\(count) \(count == 1 ? "note" : "notes")").font(.subheadline).foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            .accessibilityElement(children: .combine)
            WrapLayout(spacing: 6) {
                ForEach([FeelingArea.highPleasant, .lowPleasant, .lowUnpleasant, .highUnpleasant]) { area in chip(area) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowBackground(Color.clear)
        .padding(.top, 14).padding(.bottom, 4).padding(.leading, 2)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    }

    private func chip(_ area: FeelingArea) -> some View {
        let on = selection == area
        return Button {
            withAnimation(.snappy) { selection = on ? nil : area }
        } label: {
            HStack(spacing: 6) {
                if !on { Circle().fill(area.color).frame(width: 9, height: 9) }
                Text(area.plainName)
                if on { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(on ? Color(uiColor: .systemBackground) : area.textColor)
            .padding(.horizontal, 11).frame(minHeight: 38)
            .background(on ? AnyShapeStyle(area.textColor) : AnyShapeStyle(area.color.opacity(0.15)), in: Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: on)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
