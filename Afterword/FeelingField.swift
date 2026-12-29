import SwiftUI

/// Where you are on the feeling field: pleasantness runs left to right, energy bottom to top, each −1 to 1.
/// The further from the middle, the stronger the feeling.
struct FeelingSpot: Equatable {
    var x: Double
    var y: Double

    static let middle = FeelingSpot(x: 0, y: 0)

    var area: FeelingArea {
        y >= 0 ? (x < 0 ? .highUnpleasant : .highPleasant) : (x < 0 ? .lowUnpleasant : .lowPleasant)
    }
    private var distance: Double { max(abs(x), abs(y)) }
    /// 1 a little, 2 quite, 3 very.
    var intensity: Int { distance < 0.38 ? 1 : distance < 0.72 ? 2 : 3 }

    init(x: Double, y: Double) { self.x = max(-1, min(1, x)); self.y = max(-1, min(1, y)) }

    /// Where an earlier check-in sat, near enough to pick up from.
    init(area: FeelingArea, intensity: Int?) {
        let reach = [0.25, 0.55, 0.85][max(0, min(2, (intensity ?? 2) - 1))]
        let pleasant = area == .highPleasant || area == .lowPleasant, high = area == .highPleasant || area == .highUnpleasant
        self.init(x: pleasant ? reach : -reach, y: high ? reach : -reach)
    }

    /// How much of each corner is in this spot; adds up to 1.
    var weights: [(area: FeelingArea, weight: Double)] {
        let right = (x + 1) / 2, up = (y + 1) / 2
        return [(.highUnpleasant, (1 - right) * up), (.highPleasant, right * up),
                (.lowUnpleasant, (1 - right) * (1 - up)), (.lowPleasant, right * (1 - up))]
    }
}

/// A living shape: spiky when tense, bouncy when bright, slumped when heavy, slow and round when settled.
struct FeelingBlob: View {
    var spot: FeelingSpot
    /// Grey and still until you've touched it.
    var awake = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            Canvas { context, size in
                let path = shape(in: size, time: time)
                let color = mixed
                context.fill(path, with: .radialGradient(
                    Gradient(colors: [color.opacity(0.75), color]),
                    center: CGPoint(x: size.width * 0.4, y: size.height * 0.34), startRadius: 0, endRadius: size.width * 0.6))
            }
        }
        .accessibilityHidden(true)
    }

    private func shape(in size: CGSize, time: Double) -> Path {
        let w = spot.weights.map(\.weight)
        let tense = awake ? w[0] : 0, bright = awake ? w[1] : 0, heavy = awake ? w[2] : 0
        let radius = Double(min(size.width, size.height)) / 2 * 0.8
        let steps = 120
        var path = Path()
        for i in 0..<steps {
            let a = Double(i) / Double(steps) * 2 * .pi
            // Whole-number waves meet up with themselves, so the outline always closes.
            let calmWave = 0.035 * sin(3 * a + time * 0.9)
            let tenseWave = 0.13 * tense * sin(11 * a + time * 5) * (0.7 + 0.3 * sin(2 * a - time * 3))
            let brightWave = 0.11 * bright * sin(5 * a - time * 2.4)
            let r = radius * (0.94 + calmWave + tenseWave + brightWave)
            // Heavy sinks: wider at the bottom, lower overall.
            let sag = heavy * 0.22
            let x = cos(a) * r * (1 + sag * 0.45 * (1 + sin(a)) / 2)
            let y = sin(a) * r * (1 - sag) + radius * sag * 0.7
            let point = CGPoint(x: Double(size.width) / 2 + x, y: Double(size.height) / 2 + y)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    private var mixed: Color {
        guard awake else { return Theme.ink3.opacity(0.5) }
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        var red = 0.0, green = 0.0, blue = 0.0
        // Squared, so the middle isn't a muddy average and each corner's colour arrives sooner.
        let weights = spot.weights.map { ($0.area, $0.weight * $0.weight) }
        let total = weights.reduce(0) { $0 + $1.1 }
        for (area, weight) in weights {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(area.color).resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            red += r * weight / total; green += g * weight / total; blue += b * weight / total
        }
        return Color(red: red, green: green, blue: blue)
    }
}

/// The field itself: drag the shape to where you are, or tap a corner.
struct FeelingField: View {
    @Binding var spot: FeelingSpot
    @Binding var touched: Bool
    @State private var dragging = false
    /// Before you touch it, the shape sways a little to show it can be moved.
    @State private var sway = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let blob: CGFloat = 104

    var body: some View {
        GeometryReader { geo in
            let reach = CGSize(width: (geo.size.width - blob) / 2, height: (geo.size.height - blob) / 2)
            ZStack {
                ForEach(FeelingArea.allCases) { area in corner(area, size: geo.size) }
                FeelingBlob(spot: spot, awake: touched)
                    .frame(width: blob, height: blob)
                    .scaleEffect((dragging ? 1.08 : 1) * (touched ? 0.82 + 0.1 * Double(spot.intensity) : 1))
                    .shadow(color: .black.opacity(dragging ? 0.18 : 0.08), radius: dragging ? 18 : 8, y: dragging ? 10 : 4)
                    .position(x: geo.size.width / 2 + spot.x * reach.width, y: geo.size.height / 2 - spot.y * reach.height)
                    .offset(x: !touched && sway ? 9 : !touched && !reduceMotion ? -9 : 0)
                if !touched {
                    Text("Drag me").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.canvas).allowsHitTesting(false)
                        .offset(x: sway ? 9 : reduceMotion ? 0 : -9)
                }
            }
            .onAppear {
                guard !touched, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true)) { sway = true }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let next = FeelingSpot(x: (value.location.x - geo.size.width / 2) / reach.width,
                                       y: (geo.size.height / 2 - value.location.y) / reach.height)
                withAnimation(.interactiveSpring(duration: 0.25)) { dragging = true; touched = true; spot = next }
            }.onEnded { _ in withAnimation(.bouncy) { dragging = false } })
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .sensoryFeedback(.impact(weight: .medium), trigger: spot.area)
        .sensoryFeedback(.selection, trigger: spot.intensity)
        .accessibilityElement(children: .contain)
    }

    /// Each corner's name in its colour, over a soft glow. A button for VoiceOver, which can't drag.
    private func corner(_ area: FeelingArea, size: CGSize) -> some View {
        let right = area == .highPleasant || area == .lowPleasant, top = area == .highPleasant || area == .highUnpleasant
        let here = touched && spot.area == area
        return RadialGradient(colors: [area.color.opacity(here ? 0.55 : 0.34), area.color.opacity(0)],
                              center: UnitPoint(x: right ? 1 : 0, y: top ? 0 : 1), startRadius: 0, endRadius: size.width * 0.7)
            .overlay(alignment: Alignment(horizontal: right ? .trailing : .leading, vertical: top ? .top : .bottom)) {
                Text(area.plainName).font(.subheadline.weight(here ? .bold : .semibold)).foregroundStyle(area.textColor).padding(14)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .opacity(here && spot.intensity == 3 ? 0 : 1)   // the shape is on top of it, and the heading says it
            }
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("\(area.plainName), \(area.title.lowercased())")
            .accessibilityAddTraits(here ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { touched = true; spot = FeelingSpot(area: area, intensity: 2) }
    }
}

/// One rating as a chunky bar: slide or tap to fill it, and the word changes as you go.
struct RatingBar: View {
    let measure: CheckIn.Measure
    @Binding var value: Int?
    @State private var width: CGFloat = 1
    /// Decided once, as a drag sets off. Scrolling past an answer must never change it.
    @GestureState private var sideways: Bool?

    var body: some View {
        let share = Double(value ?? 0) / 5
        HStack(spacing: 12) {
            Image(systemName: measure.symbol).font(.subheadline.weight(.semibold)).frame(width: 24)
                .symbolEffect(.bounce, value: value)
                .foregroundStyle(measure.textColor)
            Text(value == nil ? measure.question : measure.label).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            if let value {
                Text(measure.levelWords[value - 1]).font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.ink).contentTransition(.opacity)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(alignment: .leading) {
            GeometryReader { geo in
                Rectangle().fill(measure.color.opacity(0.32)).frame(width: geo.size.width * share)
                    .onAppear { width = geo.size.width }
                    .onChange(of: geo.size.width) { _, new in width = new }
            }
        }
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { tap in
            let level = level(at: tap.location.x)
            set(level == value ? nil : level)
        })
        .gesture(DragGesture(minimumDistance: 12)
            .updating($sideways) { drag, state, _ in
                if state == nil { state = abs(drag.translation.width) > abs(drag.translation.height) }
            }
            .onChanged { drag in
                guard sideways ?? (abs(drag.translation.width) > abs(drag.translation.height)) else { return }
                set(level(at: drag.location.x))
            })
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityElement()
        .accessibilityLabel(measure.question)
        .accessibilityValue(value.map { measure.levelWords[$0 - 1] } ?? "Not answered")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(min(5, (value ?? 2) + 1))
            case .decrement: set(max(1, (value ?? 4) - 1))
            @unknown default: break
            }
        }
    }

    private func level(at x: CGFloat) -> Int { max(1, min(5, Int((x / max(width, 1) * 5).rounded(.up)))) }
    private func set(_ new: Int?) {
        guard new != value else { return }
        withAnimation(.snappy(duration: 0.2)) { value = new }
    }
}
