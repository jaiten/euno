import SwiftUI

/// Ask questions about your own entries. Answers quote your words and cite the dates they come from.
struct AssistantView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var question = ""
    @State private var answers: [AssistantAnswer] = []
    @State private var asking = false
    @FocusState private var focused: Bool

    static let suggestions = [
        "When was I happiest?",
        "What made last month hard?",
        "What did I say about work recently?",
        "What have I committed to?",
        "What was going on in my best week?",
    ]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        if answers.isEmpty { intro }
                        ForEach(Array(answers.enumerated()), id: \.offset) { index, answer in
                            AnswerView(answer: answer).id(index)
                        }
                        if asking {
                            HStack(spacing: 8) { ProgressView(); Text("Reading your journal…").foregroundStyle(.secondary) }
                                .id("asking")
                        }
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: answers.count) { _, count in withAnimation { proxy.scrollTo(count - 1, anchor: .top) } }
            }
            .safeAreaInset(edge: .bottom) { inputBar }
            .navigationTitle("Ask")
            .navigationDestination(for: UUID.self) { NoteDetailView(id: $0) }
            .toolbar {
                if !answers.isEmpty { Button("Clear") { answers = [] } }
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ask about your own words").font(.title2.weight(.semibold))
            Text("Euno looks through your notes and check-ins and answers with quotes and dates you can tap. Add a time like “last month” or “in March” to narrow it down.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Self.suggestions, id: \.self) { suggestion in
                    Button { ask(suggestion) } label: {
                        Text(suggestion).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemBackground)))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(modelNote).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var modelNote: String {
        let base = "Euno reflects patterns back to you. It isn't a therapist and can't give medical advice."
        guard let model = library.makeLanguageModel() else { return base + " Answers are built on this phone from your journal." }
        return base + (model.isOnDevice ? " Answers are written by \(model.name) on this phone."
                                        : " Answers are written by \(model.name); the relevant excerpts are sent to Anthropic.")
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask about your journal", text: $question, axis: .vertical)
                .lineLimit(1...4)
                .focused($focused)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemBackground)))
                .onSubmit { ask(question) }
            Button { ask(question) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
            }
            .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || asking)
            .accessibilityLabel("Ask")
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
    }

    private func ask(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !asking, let journal = library.journal else { return }
        question = ""
        focused = false
        asking = true
        let assistant = ReflectionAssistant(store: journal, model: library.makeLanguageModel())
        Task {
            let answer = await assistant.ask(trimmed)
            answers.append(answer)
            asking = false
        }
    }
}

struct AnswerView: View {
    let answer: AssistantAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(answer.question)
                .font(.body.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor.opacity(0.15)))
                .frame(maxWidth: .infinity, alignment: .trailing)
            if answer.showSupport {
                SupportCard()
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.pink.opacity(0.08)))
            }
            Text(answer.text)
            if !answer.citations.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(answer.citations) { citation in
                        NavigationLink(value: citation.excerpt.entryID) {
                            HStack(alignment: .top, spacing: 10) {
                                RoundedRectangle(cornerRadius: 2).fill(Color.accentColor).frame(width: 3)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("“\(citation.quote)”").italic().foregroundStyle(.primary).multilineTextAlignment(.leading)
                                    HStack(spacing: 4) {
                                        Text(DayKey.display(citation.excerpt.day))
                                        Text("· \(citation.excerpt.title)").lineLimit(1)
                                        if let mood = citation.excerpt.mood { MoodBadge(score: mood) }
                                    }
                                    .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !answer.unverifiedDates.isEmpty {
                Label("Couldn't find \(answer.unverifiedDates.joined(separator: ", ")) in your journal; treat those dates with care.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text("\(answer.range.displayLabel) · \(answer.model ?? "Built-in summary")")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
