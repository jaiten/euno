import SwiftUI

extension LibraryStore {
    /// The few people a half-typed name could be, once there are three or fewer.
    func peopleStarting(_ draft: String, besides keys: [String]) -> [Person] {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        func starts(_ name: String) -> Bool {
            name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
                || name.split(separator: " ").contains { $0.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
        }
        let found = people.filter { person in !keys.contains(person.id) && ([person.name] + person.otherNames).contains(where: starts) }
        return found.count <= 3 ? found : []
    }
}

/// Under a name being typed: people it could be, to fill in, and a way to merge as soon as it's one of them.
struct NameMatches: View {
    @Binding var draft: String
    let editing: [String]
    /// Nil where the page has its own button for it.
    var merge: ((Person) -> Void)? = nil
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let exact = library.person(called: draft, besides: editing)
        let others = library.peopleStarting(draft, besides: editing).filter { $0.id != exact?.id }
        if (exact != nil && merge != nil) || !others.isEmpty {
            WrapLayout(spacing: 8) {
                if let exact, let merge {
                    Button { merge(exact) } label: { Text("Merge with \(exact.name)") }
                        .buttonStyle(PillButtonStyle(filled: true))
                }
                ForEach(others) { person in
                    Button(person.name) { Haptics.select(); draft = person.name }
                        .buttonStyle(PillButtonStyle())
                        .accessibilityHint("Fills in this name")
                }
            }
            .transition(.opacity)
        }
    }
}

/// The name at the top of someone's page, changed where it stands.
struct PersonNameField: View {
    let person: Person
    /// A name you finished typing that someone else already has. The page asks what to do with it.
    @Binding var collision: String?
    @EnvironmentObject private var library: LibraryStore
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: $draft)
                .font(Theme.Fonts.title).focused($focused).submitLabel(.done)
                .textInputAutocapitalization(.words).autocorrectionDisabled()
                .onSubmit { focused = false }
                .onChange(of: focused) { _, now in if !now { finish(leaving: false) } }
            if focused, draft != person.name {
                NameMatches(draft: $draft, editing: [person.id]) { other in
                    collision = nil
                    draft = other.name   // so finishing has nothing left to ask
                    library.renamePerson(person.id, to: other.name)
                    Haptics.done(); focused = false
                }
                .padding(.bottom, 4)
            }
        }
        .animation(.snappy(duration: 0.2), value: draft)
        .onAppear { draft = person.name }
        .onChange(of: person.name) { _, new in if !focused { draft = new } }
        .onChange(of: collision) { _, now in if now == nil, !focused { draft = person.name } }
        .onDisappear { finish(leaving: true) }
    }

    private func finish(leaving: Bool) {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { draft = person.name; return }
        guard name != person.name, library.people.contains(where: { $0.id == person.id }) else { return }
        // Going back is a yes: the page already said they'd be merged.
        if !leaving, library.person(called: name, besides: [person.id]) != nil { collision = name } else { library.renamePerson(person.id, to: name) }
    }
}

/// Typing a name while comparing: for one person, or for everyone being merged.
struct NameSheet: View {
    let editing: [String]
    let start: String
    /// Called when people were merged.
    let merged: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let other = library.person(called: name, besides: editing)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(editing.count > 1 ? "Merge as" : "Edit name").font(Theme.Fonts.rowTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.subheadline.weight(.bold)).foregroundStyle(Theme.ink2)
                        .frame(width: 34, height: 34).background(Theme.well, in: Circle()).contentShape(Circle().inset(by: -6))
                }
                .buttonStyle(PressStyle()).accessibilityLabel("Cancel")
            }
            TextField("Name", text: $draft)
                .font(Theme.Fonts.title).focused($focused).submitLabel(.done)
                .textInputAutocapitalization(.words).autocorrectionDisabled()
                .onSubmit { if other == nil { save(name, other) } else { focused = true } }
            NameMatches(draft: $draft, editing: editing)
            Spacer(minLength: 0)
            Button { save(name, other) } label: {
                Text(other.map { "Merge with \($0.name)" } ?? (editing.count > 1 ? "Merge" : "Save")).font(.body.weight(.semibold)).lineLimit(1)
                    .foregroundStyle(Theme.onFill).frame(maxWidth: .infinity, minHeight: 50).background(Theme.accentFill, in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(PressStyle()).disabled(name.isEmpty).opacity(name.isEmpty ? 0.4 : 1)
        }
        .padding(20)
        .foregroundStyle(Theme.ink)
        .background(Theme.canvas)
        .animation(.snappy(duration: 0.2), value: draft)
        .presentationDetents([.height(270), .large])
        .onAppear { draft = start; focused = true }
    }

    private func save(_ name: String, _ other: Person?) {
        guard !name.isEmpty else { return }
        dismiss()
        if let other {
            library.mergePeople(editing, into: other.id)
            Haptics.done(); merged()
        } else if editing.count > 1 {
            let key = library.peopleEdits.key(for: name)
            let target = editing.contains(key) ? key : editing[0]
            library.mergePeople(editing.filter { $0 != target }, into: target)
            library.renamePerson(target, to: name)
            Haptics.done(); merged()
        } else if name != start {
            library.renamePerson(editing[0], to: name)
        }
    }
}
