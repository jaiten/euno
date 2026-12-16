import SwiftUI

/// Where each month sits on the scrubber's track: months share the height by how many notes they hold,
/// with a floor so a quiet month is still easy to land on.
struct ScrubberLayout: Equatable {
    struct Month: Equatable, Identifiable {
        let id: String          // "2026-12"
        let title: String       // "December 2026"
        let short: String       // "Dec"
        let year: Int
        let first: Int          // index of its newest note in the list
        let count: Int
        var top: CGFloat = 0
        var height: CGFloat = 0
    }
    let months: [Month]
    let height: CGFloat

    /// How much of each month's slice locks onto its first note, so months feel like detents.
    static let detent: CGFloat = 0.28

    /// `notes` newest first, as Home lists them.
    static func make(_ notes: [VoiceNote], height: CGFloat, calendar: Calendar = .current) -> ScrubberLayout {
        var months: [Month] = []
        for (index, note) in notes.enumerated() {
            let parts = calendar.dateComponents([.year, .month], from: note.recordedAt)
            let id = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
            if let last = months.last, last.id == id {
                months[months.count - 1] = Month(id: id, title: last.title, short: last.short, year: last.year, first: last.first, count: last.count + 1)
            } else {
                months.append(Month(id: id, title: note.recordedAt.formatted(.dateTime.month(.wide).year()),
                                    short: note.recordedAt.formatted(.dateTime.month(.abbreviated)),
                                    year: parts.year ?? 0, first: index, count: 1))
            }
        }
        guard !months.isEmpty, height > 0 else { return ScrubberLayout(months: months, height: height) }
        // Each month gets a floor, the rest is shared by note count.
        let floor = min(18, height / CGFloat(months.count))
        let spare = max(0, height - floor * CGFloat(months.count))
        let total = CGFloat(notes.count)
        var y: CGFloat = 0
        for i in months.indices {
            let h = floor + spare * CGFloat(months[i].count) / total
            months[i].top = y; months[i].height = h
            y += h
        }
        return ScrubberLayout(months: months, height: height)
    }

    func month(at y: CGFloat) -> Month? {
        let y = min(max(y, 0), height)
        return months.first { y < $0.top + $0.height } ?? months.last
    }

    /// The note under the finger. The top of each month's slice holds on that month's first note.
    func index(at y: CGFloat) -> Int? {
        guard let month = month(at: y) else { return nil }
        let local = (min(max(y, 0), height) - month.top) / max(month.height, 1)
        if local < Self.detent || month.count == 1 { return month.first }
        let along = (local - Self.detent) / (1 - Self.detent)
        return month.first + min(month.count - 1, Int(along * CGFloat(month.count)))
    }

    /// Where a note sits on the track: the inverse of `index(at:)`.
    func position(of index: Int) -> CGFloat {
        guard let month = months.last(where: { $0.first <= index }) else { return 0 }
        let offset = index - month.first
        guard offset > 0 else { return month.top }
        let along = (CGFloat(offset) + 0.5) / CGFloat(month.count)
        return month.top + month.height * (Self.detent + along * (1 - Self.detent))
    }
}

/// Which notes are on screen. Observed only by the scrubber.
@Observable final class OnScreen {
    var ids: Set<UUID> = []
}

/// Photos-style scrubbing for Home: while the list moves, a date handle appears on the right edge;
/// drag it to fly through months, each one clicking into place.
struct DateScrubber: View {
    /// Newest first, as Home lists them.
    let notes: [VoiceNote]
    let onScreen: OnScreen
    var scrollTo: (UUID) -> Void

    @State private var shown = false
    @State private var hide: Task<Void, Never>?
    @State private var dragY: CGFloat?
    @State private var lastIndex: Int?
    @State private var monthID = ""

    private let thumbHeight: CGFloat = 40
    private var visible: Bool { shown || dragY != nil }
    /// The note at the top of the screen right now.
    private var current: UUID? { notes.first { onScreen.ids.contains($0.id) }?.id }

    var body: some View {
        GeometryReader { geo in
            let track = max(1, geo.size.height - thumbHeight)
            let layout = ScrubberLayout.make(notes, height: track)
            let currentIndex = current.flatMap { id in notes.firstIndex { $0.id == id } } ?? 0
            let y = dragY ?? layout.position(of: currentIndex)
            let index = dragY.flatMap { layout.index(at: $0) } ?? currentIndex
            let note = notes.indices.contains(index) ? notes[index] : nil

            ZStack(alignment: .topTrailing) {
                if dragY != nil { ticks(layout) }
                thumb(note: note, dragging: dragY != nil)
                    .offset(y: y)
                    .gesture(drag(layout))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .coordinateSpace(name: "scrubber")
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .animation(.easeOut(duration: 0.2), value: shown)
            .animation(.snappy(duration: 0.18), value: dragY == nil)
        }
        .sensoryFeedback(.selection, trigger: monthID)
        // Shows while the list moves (not on first appearance) and fades a moment after it stops.
        .onChange(of: current) { old, _ in
            guard old != nil else { return }
            shown = true
            hide?.cancel()
            hide = Task {
                try? await Task.sleep(for: .seconds(2.5))
                if !Task.isCancelled { shown = false }
            }
        }
        .accessibilityHidden(true)
    }

    private func thumb(note: VoiceNote?, dragging: Bool) -> some View {
        HStack(spacing: 6) {
            if let note {
                Text(dragging ? note.recordedAt.formatted(.dateTime.month(.abbreviated).day().year())
                              : note.recordedAt.formatted(.dateTime.month(.wide).year()))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(Theme.ink)
            }
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
        }
        .padding(.horizontal, 14)
        .frame(height: thumbHeight)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line.opacity(0.8), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .scaleEffect(dragging ? 1.06 : 1, anchor: .trailing)
        .contentShape(Rectangle().inset(by: -12))
    }

    /// While dragging: every month's start along the track, with its name where there's room.
    private func ticks(_ layout: ScrubberLayout) -> some View {
        let showNames = layout.months.count <= 1 || (layout.height / CGFloat(layout.months.count)) >= 22
        return ZStack(alignment: .topTrailing) {
            ForEach(Array(layout.months.enumerated()), id: \.element.id) { offset, month in
                let newYear = offset == 0 || layout.months[offset - 1].year != month.year
                HStack(spacing: 6) {
                    if showNames || newYear {
                        Text(newYear && offset > 0 ? String(month.year) : month.short)
                            .font(.caption2.weight(newYear ? .bold : .medium))
                            .foregroundStyle(newYear ? Theme.ink2 : Theme.ink3)
                    }
                    Circle().fill(newYear ? Theme.ink2 : Theme.ink3.opacity(0.6)).frame(width: 4, height: 4)
                }
                .offset(y: month.top + thumbHeight / 2 - 7)
            }
        }
        .padding(.trailing, 6)
        .transition(.opacity)
    }

    private func drag(_ layout: ScrubberLayout) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("scrubber"))
            .onChanged { value in
                // The finger holds the middle of the handle.
                let target = min(max(value.location.y - thumbHeight / 2, 0), layout.height)
                dragY = target
                guard let index = layout.index(at: target), index != lastIndex, notes.indices.contains(index) else { return }
                lastIndex = index
                if let month = layout.month(at: target), month.id != monthID { monthID = month.id }
                scrollTo(notes[index].id)
            }
            .onEnded { _ in dragY = nil; lastIndex = nil }
    }
}
