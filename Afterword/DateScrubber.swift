import SwiftUI
import UIKit

/// Where a scroll view is, as numbers the scrubber can map to and from a handle position.
struct ScrollMetrics: Equatable {
    var offset: CGFloat
    var minOffset: CGFloat
    var maxOffset: CGFloat

    func fraction(at offset: CGFloat) -> CGFloat {
        guard maxOffset > minOffset else { return 0 }
        return min(max((offset - minOffset) / (maxOffset - minOffset), 0), 1)
    }
    var fraction: CGFloat { fraction(at: offset) }
    func offset(for fraction: CGFloat) -> CGFloat {
        minOffset + (maxOffset - minOffset) * min(max(fraction, 0), 1)
    }
}

/// Whether the search bar is out. It's put away until you scroll up, or pull down at the top, and goes again as you scroll on.
struct SearchReveal: Equatable {
    private(set) var shown = false
    /// How far you've gone one way without turning round.
    private var travel: CGFloat = 0
    private var last: ScrollMetrics?
    /// Near the top it stays until it can go without pulling the page along.
    static let height: CGFloat = 60

    mutating func moved(to now: ScrollMetrics, holding: Bool) {
        defer { last = now }
        // Pulled down past the top.
        if holding, now.offset < now.minOffset - 24 { set(true); return }
        // The bar coming or going changes where the top is; that isn't you scrolling.
        guard let last, last.minOffset == now.minOffset else { travel = 0; return }
        // Bouncing at either end doesn't count.
        func inside(_ offset: CGFloat) -> CGFloat { min(max(offset, now.minOffset), max(now.minOffset, now.maxOffset)) }
        let step = inside(now.offset) - inside(last.offset)
        if step * travel < 0 { travel = 0 }
        travel += step
        if travel < -24 { set(true) } else if travel > 24, now.offset > now.minOffset + Self.height { set(false) }
    }
    mutating func set(_ on: Bool) { travel = 0; if shown != on { shown = on } }
}

/// Which notes are on screen, and the list's own scroll view. Observed only by the scrubber, so
/// scrolling never redraws Home.
@Observable final class OnScreen {
    var ids: Set<UUID> = []
    /// The greeting, week and check-in cards at the top of Home. The scrubber waits until they've scrolled away.
    var header = false
    /// Where the list is scrolled to, kept current while it moves.
    var metrics = ScrollMetrics(offset: 0, minOffset: 0, maxOffset: 0)
    /// Bumped every time you move the list, so the scrubber knows to show itself.
    var moves = 0

    private(set) var searchShown = false
    @ObservationIgnored private var reveal = SearchReveal()
    func showSearch(_ on: Bool) { reveal.set(on); if searchShown != on { searchShown = on } }

    @ObservationIgnored private weak var scrollView: UIScrollView?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var sizeObservation: NSKeyValueObservation?
    @ObservationIgnored private var settingOffset = false

    var hasScrollView: Bool { scrollView?.window != nil }

    func attach(_ view: UIScrollView) {
        guard view !== scrollView else { return }
        scrollView = view
        observation = view.observe(\.contentOffset, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated { self?.update(from: view, moved: true) }
        }
        sizeObservation = view.observe(\.contentSize, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated { self?.update(from: view, moved: false) }
        }
        update(from: view, moved: false)
    }

    private func update(from view: UIScrollView, moved: Bool) {
        let inset = view.adjustedContentInset
        let next = ScrollMetrics(offset: view.contentOffset.y, minOffset: -inset.top,
                                 maxOffset: max(-inset.top, view.contentSize.height + inset.bottom - view.bounds.height))
        if next != metrics { metrics = next }
        if moved, !settingOffset, view.isTracking || view.isDecelerating {
            moves &+= 1
            reveal.moved(to: next, holding: view.isTracking)
            if searchShown != reveal.shown { searchShown = reveal.shown }
        }
    }

    /// Moves the list to a point along its whole length: 0 is the top, 1 the bottom. No animation, so it tracks the finger.
    func scroll(toFraction fraction: CGFloat) {
        guard let view = scrollView else { return }
        settingOffset = true
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: metrics.offset(for: fraction)), animated: false)
        settingOffset = false
    }

    func scrollToTop() {
        guard let view = scrollView else { return }
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: metrics.minOffset), animated: true)
    }

    /// Stops a fling in its tracks when you grab the handle.
    func stopMomentum() {
        guard let view = scrollView else { return }
        settingOffset = true
        view.setContentOffset(view.contentOffset, animated: false)
        settingOffset = false
    }
}

/// Finds the scroll view a SwiftUI List is built on, from inside one of its rows.
struct ScrollViewFinder: UIViewRepresentable {
    let onScreen: OnScreen
    func makeUIView(context: Context) -> Finder { Finder(onScreen: onScreen) }
    func updateUIView(_ view: Finder, context: Context) {}

    final class Finder: UIView {
        let onScreen: OnScreen
        init(onScreen: OnScreen) {
            self.onScreen = onScreen
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !onScreen.hasScrollView else { return }
            var view = superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            if let scroll = view as? UIScrollView { onScreen.attach(scroll) }
        }
    }
}

/// Photos-style scrubbing for Home: a date handle on the right edge, a scroll bar you can grab.
/// Its place on the edge is exactly how far down the list you are, so dragging it moves the list smoothly,
/// however the notes are spread across the months. A light tick marks each new month as it goes by.
struct DateScrubber: View {
    /// Newest first, as Home lists them.
    let notes: [VoiceNote]
    let onScreen: OnScreen

    @State private var shown = false
    @State private var hide: Task<Void, Never>?
    @State private var dragging = false
    /// Where the finger grabbed the handle, so the handle doesn't jump to centre itself under it.
    @State private var grabOffset: CGFloat = 0
    @State private var monthID = ""

    private let thumbHeight: CGFloat = 40
    private var visible: Bool { ((shown || Self.stayUp) && !onScreen.header) || dragging }
    /// Debug builds only: `-ScrubberStaysUp YES` keeps the handle up, so UI tests can grab it.
    #if DEBUG
    private static let stayUp = UserDefaults.standard.bool(forKey: "ScrubberStaysUp")
    #else
    private static let stayUp = false
    #endif

    /// The note at the top of the screen right now.
    private var topNote: VoiceNote? { notes.first { onScreen.ids.contains($0.id) } }

    var body: some View {
        GeometryReader { geo in
            let track = max(1, geo.size.height - thumbHeight)
            let y = onScreen.metrics.fraction * track
            ZStack(alignment: .topTrailing) {
                thumb(note: topNote)
                    .offset(y: y)
                    .gesture(drag(track: track, thumbY: y))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .coordinateSpace(name: "scrubber")
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .animation(.easeOut(duration: 0.2), value: visible)
        }
        .sensoryFeedback(.selection, trigger: monthID)
        .onChange(of: topNote.map(monthKey) ?? "") { _, month in if dragging { monthID = month } }
        // Shows while you move the list and fades a moment after it stops.
        .onChange(of: onScreen.moves) { _, _ in
            shown = true
            hide?.cancel()
            hide = Task {
                try? await Task.sleep(for: .seconds(2.5))
                if !Task.isCancelled, !dragging { shown = false }
            }
        }
        .accessibilityHidden(true)
    }

    private func monthKey(_ note: VoiceNote) -> String {
        let parts = Calendar.current.dateComponents([.year, .month], from: note.recordedAt)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)"
    }

    private func thumb(note: VoiceNote?) -> some View {
        HStack(spacing: 6) {
            if let note {
                Text(dragging ? note.recordedAt.formatted(.dateTime.month(.abbreviated).day().year())
                              : note.recordedAt.formatted(.dateTime.month(.wide).year()))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(Theme.ink)
                    .contentTransition(.identity)
            }
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.bold)).foregroundStyle(Theme.ink3)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 14)
        .frame(height: thumbHeight)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line.opacity(0.8), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .scaleEffect(dragging ? 1.06 : 1, anchor: .trailing)
        .animation(.snappy(duration: 0.18), value: dragging)
        .contentShape(Rectangle().inset(by: -12))
    }

    private func drag(track: CGFloat, thumbY: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("scrubber"))
            .onChanged { value in
                if !dragging {
                    dragging = true
                    grabOffset = value.startLocation.y - thumbY
                    onScreen.stopMomentum()
                }
                onScreen.scroll(toFraction: (value.location.y - grabOffset) / track)
            }
            .onEnded { _ in
                dragging = false
                hide?.cancel()
                hide = Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    if !Task.isCancelled { shown = false }
                }
            }
    }
}
