import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// What Euno's companion noticed in one note. Stored with the note; suggestions only.
struct NoteInsight: Codable, Equatable {
    enum Source: String, Codable { case onDeviceAI, basic }
    var summary: String
    var suggestedMood: Mood?
    var feelings: [String]
    var observation: String
    var question: String
    var needsSupport: Bool
    var source: Source
    var generatedAt = Date()
}

/// A warm, reflective companion that reads a note's transcript and suggests a mood.
/// Uses Apple's on-device model when this iPhone supports Apple Intelligence; nothing leaves the device.
enum Companion {
    static let disclaimer = "Euno is a reflection companion, not a therapist. Its suggestions can be wrong, and your own words and moods come first."

    /// Shown whenever a note suggests someone may be in danger.
    static let supportMessage = "It sounds like things may be really hard right now. You don't have to carry this alone. Consider reaching out to someone you trust. If you might act on thoughts of harming yourself, call or text 988 (US) or your local emergency number now."

    static var aiAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    /// Why on-device AI isn't available, in plain words, or nil when it is.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in Settings for deeper reflections."
            case .unavailable(.modelNotReady): return "Apple Intelligence is still downloading. Deeper reflections will appear once it's ready."
            case .unavailable: return "This iPhone doesn't support Apple Intelligence, so Euno uses simpler suggestions."
            }
        }
        #endif
        return "Deeper reflections need Apple Intelligence (iOS 26 or later)."
    }

    // MARK: One note

    static func insight(title: String, transcript: String, sentiment: Double?) async -> NoteInsight {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let crisis = mentionsCrisis(text)
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, !text.isEmpty {
            if var insight = try? await aiInsight(title: title, transcript: text) {
                insight.needsSupport = insight.needsSupport || crisis
                return insight
            }
        }
        #endif
        var basic = basicInsight(transcript: text, sentiment: sentiment)
        basic.needsSupport = crisis
        return basic
    }

    /// Simple suggestion from wording sentiment, used when on-device AI isn't available.
    static func basicInsight(transcript: String, sentiment: Double?) -> NoteInsight {
        let mood: Mood? = sentiment.map { $0 > 0.35 ? .happy : $0 < -0.35 ? .sad : $0.magnitude < 0.1 ? .calm : .mixed }
        let tone = sentiment.map { $0 > 0.2 ? "mostly positive" : $0 < -0.2 ? "mostly heavy" : "fairly even" } ?? "hard to read"
        return NoteInsight(
            summary: transcript.isEmpty ? "No transcript yet." : "Your wording here was \(tone).",
            suggestedMood: transcript.isEmpty ? nil : mood,
            feelings: [],
            observation: "This suggestion comes from word choice alone, so trust your own sense of how you felt.",
            question: "What was the strongest feeling in this moment, and where did you notice it?",
            needsSupport: false, source: .basic)
    }

    /// A deliberately broad check so the support card appears even when the AI is unavailable or declines.
    static func mentionsCrisis(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let phrases = ["kill myself", "killing myself", "suicide", "suicidal", "end my life", "end it all", "want to die",
                       "self harm", "self-harm", "hurt myself", "hurting myself", "don't want to be here anymore",
                       "do not want to be here anymore", "better off without me", "no reason to live"]
        return phrases.contains { lowered.contains($0) }
    }

    // MARK: Across notes

    /// A short reflection on recent notes, or nil without on-device AI.
    static func weekReflection(notes: [VoiceNote]) async -> String? {
        #if canImport(FoundationModels)
        guard #available(iOS 26, *), SystemLanguageModel.default.isAvailable, !notes.isEmpty else { return nil }
        let lines = notes.sorted { $0.recordedAt < $1.recordedAt }.suffix(14).map { note -> String in
            let day = note.recordedAt.formatted(.dateTime.weekday(.wide))
            let mood = note.mood != .unassigned ? note.mood.rawValue : (note.insight?.suggestedMood?.rawValue).map { "maybe \($0)" } ?? "no mood"
            let gist = note.insight?.summary ?? String(note.transcript.prefix(300))
            return "- \(day), \(mood): \(gist)"
        }
        let session = LanguageModelSession(instructions: instructions + """

            You are now looking back over several of the person's recent voice notes. In 3 to 5 short sentences, \
            speaking to them as "you", gently describe patterns in how they've felt and what keeps coming up, \
            name one thing that seemed to help, and end with one kind, open question for the week ahead. \
            Do not list every note. Plain text only.
            """)
        return try? await session.respond(to: "My recent notes:\n" + lines.joined(separator: "\n")).content
        #else
        return nil
        #endif
    }

    private static let instructions = """
        You are Euno, a warm, calm reflection companion inside a private voice journal. \
        You help people notice what they feel, the way a kind, attentive listener would. \
        You are not a therapist or doctor: never diagnose, never give medical or medication advice, \
        and never claim certainty about someone's feelings. Validate before you observe. \
        Stay close to what the person actually said: do not invent problems, worries or feelings \
        they did not express or clearly imply. If a note is neutral or practical, say so simply. \
        Use plain, everyday words and speak to the person as "you". Be brief.
        """

    #if canImport(FoundationModels)
    @available(iOS 26, *)
    private static func aiInsight(title: String, transcript: String) async throws -> NoteInsight {
        let session = LanguageModelSession(instructions: instructions)
        let prompt = """
            Title: \(title)
            Transcript of my voice note:
            \(transcript.prefix(5_000))
            """
        let result = try await session.respond(to: prompt, generating: GeneratedInsight.self).content
        return NoteInsight(
            summary: result.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            suggestedMood: Mood(rawValue: result.mood.lowercased()).flatMap { $0 == .unassigned ? nil : $0 },
            feelings: Array(result.feelings.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }.prefix(3)),
            observation: result.observation.trimmingCharacters(in: .whitespacesAndNewlines),
            question: result.question.trimmingCharacters(in: .whitespacesAndNewlines),
            needsSupport: result.needsSupport, source: .onDeviceAI)
    }
    #endif
}

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
struct GeneratedInsight {
    @Guide(description: "One or two sentences on what the person talked about, starting with \"You\".")
    var summary: String
    @Guide(description: "The one mood that best fits how the person seems to feel overall.",
           .anyOf(["happy", "excited", "calm", "sad", "anxious", "frustrated", "mixed"]))
    var mood: String
    @Guide(description: "Up to three feelings the person expressed or clearly implied, each one or two plain words, e.g. \"relieved\", \"left out\". Fewer is fine; leave it empty if none are clear.", .maximumCount(3))
    var feelings: [String]
    @Guide(description: "One or two gentle sentences that first validate, then point out something the person might not have noticed.")
    var observation: String
    @Guide(description: "One short, open, kind question to help the person reflect further.")
    var question: String
    @Guide(description: "True only if the person expresses thoughts of suicide, self-harm, or being in danger.")
    var needsSupport: Bool
}
#endif
