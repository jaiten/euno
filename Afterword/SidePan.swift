import SwiftUI
import UIKit

/// A sideways swipe over whatever it's put behind. Once it's under way, the button or list under your finger is let go,
/// so a swipe that starts on a button never also presses it. Up-and-down movement is left to the page.
struct SidePan: UIViewRepresentable {
    var on = true
    /// Goes ahead of any other sideways swipe here: the bar at the bottom lies over pages that have their own.
    var first = false
    /// Whether a swipe setting off this way (-1 left, 1 right) means anything here.
    var starts: (CGFloat) -> Bool = { _ in true }
    let moved: (CGFloat) -> Void
    /// How far it went and how far it was heading, or nil if iOS interrupted it.
    let ended: ((distance: CGFloat, heading: CGFloat)?) -> Void

    func makeUIView(context: Context) -> Catcher { Catcher() }
    func updateUIView(_ view: Catcher, context: Context) { view.pan = self }
    static func dismantleUIView(_ view: Catcher, coordinator: ()) { view.detach() }

    final class Catcher: UIView, UIGestureRecognizerDelegate {
        var pan: SidePan?
        private lazy var recognizer: UIPanGestureRecognizer = {
            let made = UIPanGestureRecognizer(target: self, action: #selector(swiped))
            made.maximumNumberOfTouches = 1
            made.delegate = self
            return made
        }()

        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError() }

        /// Listens on the whole screen, above the buttons, because only something above them can take a touch off them.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window, let root = window.rootViewController?.view else { return }
            if isDescendant(of: root) { root.addGestureRecognizer(recognizer); return }
            // In a sheet, which lies beside the main page rather than in it.
            var top: UIView = self
            while let above = top.superview, above !== window { top = above }
            top.addGestureRecognizer(recognizer)
        }
        func detach() { recognizer.view?.removeGestureRecognizer(recognizer) }

        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard gesture === recognizer else { return super.gestureRecognizerShouldBegin(gesture) }
            guard let pan, pan.on, bounds.contains(recognizer.location(in: self)) else { return false }
            // A quick flick can begin before it has a speed; how far it's gone says the same.
            var speed = recognizer.velocity(in: self)
            if abs(speed.x) + abs(speed.y) < 1 { speed = recognizer.translation(in: self) }
            return abs(speed.x) > abs(speed.y) * 1.3 && pan.starts(speed.x < 0 ? -1 : 1)
        }

        /// Only touches that land here, so nothing elsewhere ever waits for it.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            pan?.on == true && bounds.contains(touch.location(in: self))
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            if let catcher = other.delegate as? Catcher { return pan?.first == true && catcher.pan?.first == false }
            // Going back a screen by swiping anywhere on it waits until this has had its chance, or the two move at once.
            // iOS counts that as an edge swipe too, so it's where the finger landed that tells the real ones apart.
            return other is UIPanGestureRecognizer && !(other.view is UIScrollView) && gesture.location(in: nil).x > 24
        }

        @objc private func swiped() {
            switch recognizer.state {
            case .began: recognizer.setTranslation(.zero, in: self)
            case .changed: pan?.moved(recognizer.translation(in: self).x)
            case .ended:
                let distance = recognizer.translation(in: self).x
                pan?.ended((distance, distance + recognizer.velocity(in: self).x * 0.2))
            case .cancelled, .failed: pan?.ended(nil)
            default: break
            }
        }
    }
}

/// A page with a drawer behind its left edge. It keeps the finger's position to itself, so the page isn't redrawn as it slides.
struct SideDrawer<Page: View, Drawer: View>: View {
    @Binding var isOpen: Bool
    let canSwipe: Bool
    let page: Page
    let drawer: Drawer
    @State private var drag: CGFloat = 0
    /// Stays true until the page has finished sliding back over the drawer.
    @State private var uncovered = false

    var body: some View {
        GeometryReader { geo in
            let width = min(geo.size.width * 0.84, 360)
            let open = min(max((isOpen ? width : 0) + drag, 0), width)
            ZStack(alignment: .leading) {
                // Only there while it can be seen, so VoiceOver never wanders into it.
                if open > 0 || uncovered {
                    drawer.frame(width: width).offset(x: (open - width) * 0.35).transition(.identity)
                }
                page
                    .accessibilityHidden(isOpen)
                    .overlay {
                        if open > 0 {
                            Color.black.opacity(0.16 * open / width).ignoresSafeArea()
                                .contentShape(Rectangle())
                                .onTapGesture { settle(open: false) }
                                .accessibilityElement().accessibilityLabel("Close your chats").accessibilityAddTraits(.isButton)
                        }
                    }
                    .overlay(alignment: .leading) { Theme.line.frame(width: 0.5).ignoresSafeArea().opacity(open > 0 ? 1 : 0) }
                    .offset(x: open)
            }
            .background {
                SidePan(on: canSwipe, starts: { isOpen ? $0 < 0 : $0 > 0 }, moved: { drag = $0 }) { end in
                    guard let end else { return settle(open: isOpen) }
                    settle(open: (isOpen ? width : 0) + end.heading > width / 2)
                }
                .ignoresSafeArea()
            }
        }
        .onChange(of: isOpen || drag > 0) { _, now in
            if now { uncovered = true; return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { if !isOpen, drag <= 0 { uncovered = false } }
        }
    }

    private func settle(open: Bool) {
        if open != isOpen { Haptics.tap() }
        withAnimation(.snappy(duration: 0.28)) { isOpen = open; drag = 0 }
    }
}

/// Pages you turn sideways, like a calendar's months: the next one comes in beside the one leaving, under your finger.
/// Each page keeps its own place in the row, so another swipe or tap can take over while one is still moving.
struct Turnable<Page: View>: View {
    let on: Bool
    /// The page on show, and the pages there are.
    let index: Int
    let pages: ClosedRange<Int>
    /// Set to -1 or 1 to turn it without a swipe.
    @Binding var asked: Int?
    /// Told once the pages have come to rest, so whatever depends on it isn't worked out while they move.
    let rested: (Int) -> Void
    @ViewBuilder let page: (Int) -> Page
    /// Where it's heading, which is ahead of `index` until it rests there.
    @State private var at: Int

    init(on: Bool, index: Int, pages: ClosedRange<Int>, asked: Binding<Int?>, rested: @escaping (Int) -> Void, @ViewBuilder page: @escaping (Int) -> Page) {
        self.on = on; self.index = index; self.pages = pages; _asked = asked; self.rested = rested; self.page = page
        _at = State(initialValue: index)
    }

    var body: some View {
        let now = min(max(at, pages.lowerBound), pages.upperBound)
        // Everything between where it was and where it's going, and one more either side, ready to slide in.
        let first = max(pages.lowerBound, min(index, now) - 1), last = min(pages.upperBound, max(index, now) + 1)
        PageSlider(on: on, at: now, index: index, pages: pages, shown: (first...max(first, last)).map { .init(id: $0, view: page($0)) },
                   asked: $asked, go: { at = $0 }, rested: { if $0 != index { rested($0) } })
            .onChange(of: index) { _, new in if new != at { at = new } }
    }
}

/// The moving part of `Turnable`. It alone redraws as your finger moves.
private struct PageSlider<Page: View>: View {
    struct Item: Identifiable { let id: Int; let view: Page }
    let on: Bool
    let at: Int, index: Int
    let pages: ClosedRange<Int>
    let shown: [Item]
    @Binding var asked: Int?
    let go: (Int) -> Void
    let rested: (Int) -> Void
    @State private var lean: CGFloat = 0
    @State private var width: CGFloat = 0
    /// Kept out of the view's state: changing it must not redraw the pages in the middle of a move.
    private final class Motion { var turn = 0, resting = true }
    @State private var motion = Motion()
    /// Wide enough that the next page doesn't show in the margins.
    private let gap: CGFloat = 24
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        PageStack {
            ForEach(shown) { item in
                item.view
                    .geometryGroup() // Moves as one piece, whatever's animating inside it
                    .offset(x: CGFloat(item.id) * (width + gap)) // Its own place, which never changes
                    .layoutValue(key: PageStack.Sizes.self, value: item.id == index)
                    .allowsHitTesting(item.id == at)
                    .accessibilityHidden(item.id != at)
                    .transition(.identity)
            }
        }
        // Only the row as a whole moves, so a page added halfway through a move is in step with the rest.
        .offset(x: lean - CGFloat(at) * (width + gap))
        .background {
            GeometryReader { geo in Color.clear.onChange(of: geo.size.width, initial: true) { _, now in width = now } }
        }
        .background {
            // While the pages move, every swipe is for them. At the first page, a swipe back is left to the screen.
            SidePan(on: on, starts: { $0 < 0 || at > pages.lowerBound || !motion.resting }, moved: drag) { end in
                let way = (end?.heading ?? 0) < 0 ? 1 : -1
                let far = end.map { abs($0.heading) > width * 0.35 && $0.distance * $0.heading > 0 } ?? false
                // A moment later, so it isn't mixed up with the button under the finger letting go.
                DispatchQueue.main.async { move(far ? way : 0) }
            }
        }
        .onChange(of: asked) { _, way in if let way { asked = nil; move(way) } }
    }

    private func drag(_ distance: CGFloat) {
        let end = distance < 0 ? at == pages.upperBound : at == pages.lowerBound
        let to = end ? distance * 0.2 : min(max(distance, -width), width)
        // Caught while still moving: ease to the finger rather than jump to it.
        if motion.resting { lean = to } else { withAnimation(.interactiveSpring(response: 0.16, dampingFraction: 1)) { lean = to } }
    }

    private func move(_ way: Int) {
        let to = min(max(at + way, pages.lowerBound), pages.upperBound)
        if to != at { Haptics.select() }
        motion.turn += 1
        let mine = motion.turn
        if still { lean = 0; go(to); DispatchQueue.main.async { rested(to) }; return }
        motion.resting = false
        withAnimation(.snappy(duration: 0.3), completionCriteria: .logicallyComplete) { lean = 0; go(to) } completion: {
            guard mine == motion.turn else { return }
            motion.resting = true
            var quiet = Transaction(); quiet.disablesAnimations = true
            withTransaction(quiet) { rested(to) }
        }
    }
}

/// Pages on top of each other, as tall as the one that counts.
private struct PageStack: Layout {
    struct Sizes: LayoutValueKey { static let defaultValue = false }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        (subviews.first { $0[Sizes.self] } ?? subviews.first)?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil)) }
    }
}

/// How a floating or round button answers a finger: it gives a little.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.snappy(duration: configuration.isPressed ? 0.1 : 0.25), value: configuration.isPressed)
    }
}
