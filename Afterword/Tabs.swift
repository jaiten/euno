import SwiftUI

/// Where you are, and the things any tab can start: a recording, a check-in, a chat about something.
@MainActor
final class Navigator: ObservableObject {
    static let shared = Navigator()
    enum Tab: CaseIterable, Identifiable {
        case notes, history, chat, you
        var id: Self { self }
        var title: String {
            switch self { case .notes: "Notes"; case .history: "History"; case .chat: "Chat"; case .you: "You" }
        }
        var symbol: String {
            switch self { case .notes: "waveform"; case .history: "calendar"; case .chat: "bubble.left"; case .you: "person" }
        }
        var filled: String { self == .notes || self == .history ? symbol : symbol + ".fill" }
    }
    @Published private(set) var tab = Tab.notes {
        willSet {
            guard newValue != tab else { return }
            let all = Tab.allCases
            fromRight = all.firstIndex(of: newValue)! > all.firstIndex(of: tab)!
            order.removeAll { $0 == newValue }; order.append(newValue)
            // Between two pages with a bar, one bar stays put on top while the pages move beneath it.
            if tab != .chat, newValue != .chat { holdBar() } else { turning = false }
        }
    }
    /// While one tab gives way to another, the pages leave drawing the bar to the one on top.
    @Published private(set) var turning = false
    private var turns = 0
    private func holdBar() {
        turning = true; turns += 1
        let turn = turns
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { if turn == self.turns { self.turning = false } }
    }
    /// Which side the tab you just picked comes in from: the side it's on in the bar.
    private(set) var fromRight = true
    /// The tabs from bottom to top, so a new one comes in over the one you were on.
    private(set) var order = Tab.allCases
    /// Goes up when you tap the tab you're already on.
    @Published private(set) var again = 0
    @Published var recording = false
    @Published var checkingIn = false
    private(set) var prompt: String?
    /// Words waiting to go in the chat's message field.
    @Published var draft: String?
    /// Goes up when anything open over a tab should close.
    @Published private(set) var closeAll = 0

    /// Where Chat's way back leads.
    @Published private(set) var beforeChat = Tab.notes

    func go(_ next: Tab) {
        if next == tab { again += 1; return }
        Haptics.select()
        if next == .chat { beforeChat = tab }
        tab = next
    }

    func record(_ prompt: String? = nil) { self.prompt = prompt; recording = true }
    /// Once the sheet it came from has finished closing.
    func recordAfterClosing(_ prompt: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { self.record(prompt) }
    }
    func recordingClosed() { prompt = nil }

    func chat(about text: String) {
        ChatStore.app.current = nil
        draft = text
        if tab != .chat { go(.chat) }
    }

    /// Opened from a reminder: puts away whatever is open, then does what the reminder is for.
    func fromReminder(_ start: @escaping () -> Void) {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        let covered = windows.contains { $0.rootViewController?.presentedViewController != nil }
        closeAll += 1; checkingIn = false; tab = .notes
        if covered { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: start) } else { start() }
    }
}

/// The app's four tabs. Each stays alive once opened, so it's where you left it.
struct RootView: View {
    @StateObject private var nav = Navigator.shared
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var reminder = CheckInReminder.shared
    @State private var opened: Set<Navigator.Tab> = [.notes]
    @Namespace private var zoom

    var body: some View {
        ZStack {
            ForEach(Navigator.Tab.allCases) { tab in
                if opened.contains(tab) || nav.tab == tab {
                    page(tab)
                        .modifier(PageTurn(on: nav.tab == tab, fromRight: nav.fromRight, atOnce: opened == [tab]))
                        .zIndex(Double(nav.order.firstIndex(of: tab) ?? 0))
                }
            }
            TabBar(home: nil)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .opacity(nav.turning ? 1 : 0)
                .allowsHitTesting(nav.turning).accessibilityHidden(true)
                .zIndex(10)
        }
        // Gets the other tabs ready one at a time once Home has settled, so the first visit moves as smoothly as the rest.
        .task {
            await library.untilLoaded()
            for tab in [Navigator.Tab.history, .chat, .you] {
                try? await Task.sleep(for: .milliseconds(900))
                if Task.isCancelled { return }
                opened.insert(tab)
            }
        }
        .environmentObject(nav)
        .environment(\.recordZoom, zoom)
        .onChange(of: nav.tab) { _, tab in opened.insert(tab) }
        .fullScreenCover(isPresented: $nav.recording, onDismiss: { nav.recordingClosed() }) {
            RecorderView(prompt: nav.prompt).growing(from: nav.tab, in: zoom)
        }
        .sheet(isPresented: $nav.checkingIn) { CheckInView() }
        .onChange(of: reminder.recordRequested, initial: true) { _, requested in
            guard requested else { return }
            reminder.recordRequested = false
            if !nav.recording { nav.fromReminder { nav.record() } }
        }
        .onChange(of: reminder.openRequested, initial: true) { _, requested in
            guard requested else { return }
            reminder.openRequested = false
            // Opened from the reminder at launch: wait for the check-ins to load before deciding.
            Task {
                await library.untilLoaded()
                if !nav.recording, CheckIns.today(library.checkIns) == nil { nav.fromReminder { nav.checkingIn = true } }
            }
        }
    }

    @ViewBuilder private func page(_ tab: Navigator.Tab) -> some View {
        switch tab {
        case .notes: LibraryView()
        case .history: HistoryView()
        case .chat: ChatView()
        case .you: YouView()
        }
    }
}

/// Changing tabs: the new page fades in over the old one while sliding the last little way from its side of the bar.
/// The old one stays put underneath until it's covered, so nothing dims in between, and quick taps never jump.
private struct PageTurn: ViewModifier {
    let on: Bool
    let fromRight: Bool
    /// The first page of all is simply there.
    let atOnce: Bool
    @State private var arrived = false
    @State private var settled = false
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        let first = atOnce && on
        content
            .offset(x: settled || first || still ? 0 : (fromRight ? 36 : -36))
            .background(Theme.canvas.ignoresSafeArea())
            // Faded as one picture. Layer by layer, the page's edge would show as it slides.
            .compositingGroup()
            .opacity(arrived || first ? 1 : 0)
            .allowsHitTesting(on).accessibilityHidden(!on)
            .task(id: on) {
                if on {
                    // The fade is over before the slide, so two pages of text are hardly ever seen at once.
                    withAnimation(.easeOut(duration: 0.16)) { arrived = true }
                    withAnimation(.smooth(duration: 0.34)) { settled = true }
                } else if arrived {
                    try? await Task.sleep(for: .milliseconds(360))
                    if !Task.isCancelled { arrived = false; settled = false }
                }
            }
    }
}

private struct RecordZoomKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }
extension EnvironmentValues {
    /// Ties the record button to the recorder that grows out of it.
    var recordZoom: Namespace.ID? { get { self[RecordZoomKey.self] } set { self[RecordZoomKey.self] = newValue } }
}

private extension View {
    /// Opens out of the record button and closes back into it. Before iOS 18, the usual slide up.
    @ViewBuilder func growing(from tab: Navigator.Tab, in zoom: Namespace.ID) -> some View {
        if #available(iOS 18, *) { navigationTransition(.zoom(sourceID: tab, in: zoom)) } else { self }
    }
    @ViewBuilder func grows(_ tab: Navigator.Tab?, in zoom: Namespace.ID?) -> some View {
        if #available(iOS 18, *), let zoom, let tab { matchedTransitionSource(id: tab, in: zoom) { $0.clipShape(.rect(cornerRadius: 29)) } } else { self }
    }
}

/// Whether the keyboard is up, so the tab bar can step aside for it.
@MainActor
final class Keyboard: ObservableObject {
    static let shared = Keyboard()
    @Published private(set) var up = false
    private init() {
        for (name, value) in [(UIResponder.keyboardWillShowNotification, true), (UIResponder.keyboardWillHideNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.up != value { withAnimation(.snappy(duration: 0.25)) { self?.up = value } } }
            }
        }
    }
}

/// The bar at the bottom of Notes, History and You: the tabs, and a round button to record. Chat keeps the bottom for your message.
struct TabBar: View {
    /// The page this bar is on. Each has its own, all in the same place, so they look like one.
    /// Nil for the one that covers the change from one to another.
    let home: Navigator.Tab?
    @EnvironmentObject private var nav: Navigator
    @Environment(\.recordZoom) private var zoom
    @Namespace private var bar
    @ObservedObject private var keyboard = Keyboard.shared

    var body: some View {
        if !keyboard.up {
            HStack(spacing: 10) {
                HStack(spacing: 0) { ForEach(Navigator.Tab.allCases) { item($0) } }
                    .padding(4)
                    .floatingGlass()
                    // The highlight glides to the tab you pick.
                    .animation(.snappy(duration: 0.3), value: nav.tab)
                action
            }
            .padding(.horizontal, 20).padding(.top, 8)
            // Sits a little into the home indicator's space, like the system's own bar.
            .padding(.bottom, -6)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func item(_ tab: Navigator.Tab) -> some View {
        let on = nav.tab == tab
        return Button { nav.go(tab) } label: {
            VStack(spacing: 2) {
                Image(systemName: on ? tab.filled : tab.symbol).font(.system(size: 19, weight: .medium)).frame(height: 24)
                Text(tab.title).font(.caption2.weight(on ? .semibold : .medium))
            }
            .foregroundStyle(on ? Theme.ink : Theme.ink2)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background { if on { Capsule().fill(Theme.ink.opacity(0.08)).matchedGeometryEffect(id: "on", in: bar) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private var action: some View {
        Button { Haptics.tap(); nav.record() } label: {
            Image(systemName: "mic.fill").font(.system(size: 21, weight: .semibold)).foregroundStyle(Theme.onFill)
                .frame(width: 58, height: 58).background(Theme.accentFill, in: Circle()).contentShape(Circle())
        }
        .grows(home, in: zoom)
        .buttonStyle(PressStyle())
        .contextMenu {
            Button { nav.record() } label: { Label("Record a note", systemImage: "mic") }
            Button { nav.checkingIn = true } label: { Label("Check in", systemImage: "checkmark.circle") }
        }
        .accessibilityLabel("Record a voice note")
    }
}

/// What scrolls under a floating bar blurs away, more the lower it gets.
struct BlurFade: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(colors: [Theme.canvas.opacity(0), Theme.canvas.opacity(0.75)], startPoint: .top, endPoint: .bottom)
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.45)], startPoint: .top, endPoint: .bottom))
        .padding(.top, -26)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// The tab bar under a tab's first page. Pages opened from it have the whole screen.
    func tabBar(_ home: Navigator.Tab) -> some View { modifier(TabBarInset(home: home)) }
}

private struct TabBarInset: ViewModifier {
    let home: Navigator.Tab
    @EnvironmentObject private var nav: Navigator
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            TabBar(home: home).opacity(nav.turning ? 0 : 1).frame(maxWidth: .infinity).background { BlurFade() }
        }
    }
}

/// Small vibrations. iOS leaves them out when you've turned haptics off.
@MainActor
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notice = UINotificationFeedbackGenerator()
    private static var lastTick = Date.distantPast

    static func tap() { light.impactOccurred() }
    static func select() { selection.selectionChanged() }
    static func done() { soft.impactOccurred(intensity: 0.9) }
    static func saved() { notice.notificationOccurred(.success) }
    static func problem() { notice.notificationOccurred(.warning) }
    /// The faint patter of an answer being written, never more than eight a second.
    static func tick() {
        guard Date().timeIntervalSince(lastTick) > 0.125, UIApplication.shared.applicationState == .active else { return }
        lastTick = Date()
        soft.impactOccurred(intensity: 0.4)
    }
}
