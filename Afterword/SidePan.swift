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
            let speed = recognizer.velocity(in: self)
            return abs(speed.x) > abs(speed.y) * 1.3 && pan.starts(speed.x < 0 ? -1 : 1)
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            pan?.first == true && (other.delegate as? Catcher)?.pan?.first == false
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
struct Turnable<Page: View>: View {
    let on: Bool
    let page: Page
    let before: Page
    /// Nil when there's nothing further on; the page then only leans.
    let after: Page?
    /// Set to -1 or 1 to turn it without a swipe.
    @Binding var asked: Int?
    let turned: (Int) -> Void
    @State private var lean: CGFloat = 0
    @State private var width: CGFloat = 0
    @State private var turning = false
    /// Tapped again before the last turn finished: done next, so quick taps aren't lost.
    @State private var waiting: Int?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        page
            .offset(x: lean)
            .overlay(alignment: .top) { if lean > 0 { before.offset(x: lean - width).allowsHitTesting(false).accessibilityHidden(true) } }
            .overlay(alignment: .top) { if lean < 0, let after { after.offset(x: lean + width).allowsHitTesting(false).accessibilityHidden(true) } }
            .background {
                GeometryReader { geo in Color.clear.onChange(of: geo.size.width, initial: true) { _, now in width = now } }
            }
            .background {
                SidePan(on: on && !turning, moved: { lean = $0 < 0 && after == nil ? $0 * 0.2 : min(max($0, -width), width) }) { end in
                    let way = (end?.heading ?? 0) < 0 ? 1 : -1
                    if let end, abs(end.heading) > width * 0.35, end.distance * end.heading > 0 { turn(way) } else { settle() }
                }
            }
            .onChange(of: asked) { _, way in if let way { asked = nil; turn(way) } }
    }

    private func settle() { withAnimation(.snappy(duration: 0.3)) { lean = 0 } }

    private func turn(_ way: Int) {
        guard !turning else { waiting = way; return }
        guard way < 0 || after != nil else { return settle() }
        Haptics.select()
        if still { lean = 0; turned(way); return }
        turning = true
        // The page coming in has to be on screen before it can slide.
        if lean == 0 { lean = way < 0 ? 0.5 : -0.5 }
        DispatchQueue.main.async {
            withAnimation(.snappy(duration: 0.3), completionCriteria: .logicallyComplete) { lean = way < 0 ? width : -width } completion: {
                // It's exactly where the real page will be, so the swap can't be seen.
                var swap = Transaction(); swap.disablesAnimations = true
                withTransaction(swap) { lean = 0; turned(way) }
                turning = false
                if let next = waiting { waiting = nil; DispatchQueue.main.async { turn(next) } }
            }
        }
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
