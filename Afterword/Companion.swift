import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// What Afterword's companion noticed in one note. Stored with the note; suggestions only.
struct NoteInsight: Codable, Equatable {
    enum Source: String, Codable { case onDeviceAI, cloudAI, basic }
    var summary: String
    var suggestedMood: Mood?
    var feelings: [String]
    var observation: String
    var question: String
    var needsSupport: Bool
    var source: Source
    var generatedAt = Date()
    /// Which model wrote it, for cloud reflections ("gemini-flash-latest via Google Gemini").
    var model: String? = nil
    /// Why a deeper reflection wasn't possible this time, shown with simple suggestions.
    var fallbackReason: String? = nil
    /// True when Afterword AI was only briefly out of reach (offline, overloaded, the app paused mid-request):
    /// the note waits to be tried again instead of keeping a simple suggestion. Never stored.
    var retryLater: Bool? = nil
    /// Lasting things the companion learned about the person from this note.
    var learned: [String]? = nil
    /// Circumstances true right now that will change ("Is travelling in Japan"), remembered with a date.
    var situations: [String]? = nil
    /// How the person sounded, from the AI listening to the recording itself (only with Hear My Voice on).
    var heard: String? = nil
    /// A short heading the AI gave the note, used while the note still has its default "Recording …" title.
    var title: String? = nil
    /// How much of the note each feeling took up, as the AI judged it.
    var feelingMix: [FeelingShare]? = nil
    /// People the note talks about. Nil when it hasn't been looked for yet.
    var people: [PersonMention]? = nil
    /// The AI's main takeaway from the note, a sentence or two. Nil until the details have been written.
    var takeaway: String? = nil
    /// The specific things the note covered: events, names, decisions.
    var keyPoints: [String]? = nil
    /// Short phrases the person said, word for word, that carried the most weight.
    var quotes: [String]? = nil
    /// How the feeling moved through the note ("tense → calmer"). Nil when it stayed level or wasn't asked for.
    var arc: String? = nil
    /// Things the person said they'd do or decided ("Call Maya on Sunday").
    var intentions: [String]? = nil
    /// A full account of what the note covered, in order, with the specifics.
    var story: String? = nil
    /// Each subject the note covered, with what was said about it and how it sat.
    var threads: [NoteThread]? = nil
    /// An open question that grows out of this note, to answer out loud.
    var ask: String? = nil
    /// Stores a note's in-depth breakdown.
    mutating func apply(_ details: Companion.Details) {
        takeaway = details.takeaway.isEmpty ? nil : details.takeaway
        keyPoints = details.keyPoints
        story = details.story.isEmpty ? nil : details.story
        threads = details.threads.isEmpty ? nil : details.threads
        quotes = details.quotes
        intentions = details.intentions.isEmpty ? nil : details.intentions
        ask = details.ask.isEmpty ? nil : details.ask
    }

    var hasDetails: Bool { keyPoints != nil }
    /// Details written since the fuller breakdown (the account and the subjects) existed.
    var hasFullDetails: Bool { hasDetails && (story != nil || threads != nil) }
    /// Its topics open up into specifics, or it has none to open.
    var hasOpenTopics: Bool { hasFullDetails && (threads ?? []).allSatisfy { $0.points != nil } }

    /// The one thing worth noticing. Reflections from before the mirror carried a question and a longer,
    /// gentler observation; for those the takeaway is the closer fit.
    var notice: String? {
        let observation = self.observation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !question.isEmpty, let takeaway, !takeaway.isEmpty { return takeaway }
        return observation.isEmpty ? takeaway : observation
    }

    var isDeep: Bool { source != .basic }

    /// What to answer out loud: the note's own question, or for notes read before it had one, a plain one that fits how it felt.
    var questionToAnswer: String {
        if let ask, !ask.isEmpty { return ask }
        if !question.isEmpty { return question }
        switch mix.first.flatMap({ FeelingColor.area(of: $0.feeling) }) {
        case .highUnpleasant: return "What feels most unsettled about this now?"
        case .highPleasant: return "What do you want to remember about this?"
        case .lowUnpleasant: return "What part of this is hardest to say?"
        case .lowPleasant: return "What made room for this feeling?"
        case nil: return "What stands out when you look back at this?"
        }
    }
}

/// One subject a note covered: "Work deadline", the gist of what was said about it, and more to open up.
struct NoteThread: Codable, Equatable, Hashable {
    var topic: String
    /// The gist, in a sentence. Notes read before topics opened up hold the whole passage here instead.
    var detail: String
    /// The specifics behind the gist. Nil for notes read before topics had them; empty when there was nothing to add.
    var points: [String]? = nil
    /// The person's own words where the subject comes up, to play it from there.
    var quote: String? = nil
    /// The feeling that went with it, one of the app's own words.
    var feeling: String? = nil

    /// What to show folded: the first sentence, for older notes whose passage is longer.
    var gist: String { sentences.first ?? detail }
    /// What opening it adds.
    var more: [String] {
        if let points, !points.isEmpty { return points }
        return Array(sentences.dropFirst())
    }
    private var sentences: [String] {
        guard points?.isEmpty ?? true else { return [detail] }
        var found: [String] = []
        detail.enumerateSubstrings(in: detail.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty { found.append(sentence) }
        }
        return found
    }
}

extension NoteThread {
    /// Puts each thing you said you'd do under the topic it belongs to, by the words they share. What fits nowhere is left over.
    static func place(_ intentions: [String], in threads: [NoteThread]) -> (byTopic: [String: [String]], left: [String]) {
        func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count > 3 && !["with", "that", "this", "from", "your", "have", "about", "some", "more"].contains($0) })
        }
        let topics = threads.map { ($0.topic, words([$0.topic, $0.detail, $0.quote ?? ""].joined(separator: " ") + " " + ($0.points ?? []).joined(separator: " "))) }
        var byTopic: [String: [String]] = [:], left: [String] = []
        for intention in intentions {
            let said = words(intention)
            let best = topics.map { ($0.0, $0.1.intersection(said).count) }.max { $0.1 < $1.1 }
            if let best, best.1 > 0 { byTopic[best.0, default: []].append(intention) } else { left.append(intention) }
        }
        return (byTopic, left)
    }
}

/// A note's recording, made small to send to the AI.
struct AudioClipInput {
    var wav: Data
    var seconds: Double
    var partial: Bool
}

/// Someone a note mentions: a name ("Maya") or, without one, a role ("Mom", "Manager").
struct PersonMention: Codable, Equatable, Hashable {
    var name: String
    var relation: String? = nil

    /// Reads "Maya (sister)", "Maya – sister" or "Maya".
    static func parse(_ text: String) -> PersonMention? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var relation: String?
        if let open = raw.firstIndex(of: "("), raw.hasSuffix(")") {
            relation = String(raw[raw.index(after: open)..<raw.index(before: raw.endIndex)])
            raw = String(raw[..<open])
        } else if let dash = raw.range(of: " – ") ?? raw.range(of: " - ") ?? raw.range(of: ": ") {
            relation = String(raw[dash.upperBound...])
            raw = String(raw[..<dash.lowerBound])
        }
        return make(name: raw, relation: relation)
    }

    static func make(name: String, relation: String?) -> PersonMention? {
        var name = name.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'.,")))
        if name.lowercased().hasPrefix("my ") { name = String(name.dropFirst(3)) }
        guard name.count >= 2, name.count <= 40, !isVague(name)
        else { return nil }
        name = name.prefix(1).uppercased() + name.dropFirst()
        let relation = relation?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return PersonMention(name: name, relation: (relation?.isEmpty ?? true) || relation == name.lowercased() ? nil : relation)
    }
}

/// A warm, reflective companion that reads a note's transcript and suggests a mood.
/// Uses Apple's on-device model when this iPhone supports Apple Intelligence; nothing leaves the device.
enum Companion {
    static let disclaimer = "Afterword is a reflection companion, not a therapist. Its suggestions can be wrong, and your own words and moods come first."

    /// Shown whenever a note suggests someone may be in danger.
    static let supportMessage = "It sounds like things may be really hard right now. You don't have to carry this alone. Consider reaching out to someone you trust. If you might act on thoughts of harming yourself, call or text 988 (US) or your local emergency number now."

    /// Apple's on-device model is ready on this iPhone.
    static var appleAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    /// Which model writes reflections on this iPhone, in plain words.
    static var engineName: String {
        appleAvailable ? "Apple Intelligence" : AfterwordAI.isConfigured ? "Afterword AI" : "Simple suggestions"
    }

    /// Some model (Apple's or Afterword AI) can write deeper reflections.
    static var aiAvailable: Bool { appleAvailable || CloudAI.Configuration.current() != nil }

    /// Why deeper reflections aren't available, in plain words, or nil when they are.
    static var unavailableReason: String? {
        if aiAvailable { return nil }
        return (appleReason ?? "") + " Afterword AI isn't set up in this build."
    }

    private static var appleReason: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.appleIntelligenceNotEnabled): return "Apple Intelligence is turned off."
            case .unavailable(.modelNotReady): return "Apple Intelligence is still downloading."
            case .unavailable: return "This iPhone doesn't support Apple Intelligence."
            }
        }
        #endif
        return "Apple Intelligence needs iOS 26 and an iPhone 15 Pro or newer."
    }

    // MARK: One note

    /// A reflection on one note: Apple's on-device model first, then the cloud model from Settings,
    /// then a simple word-choice suggestion. `context` is what the companion knows about the person.
    static func insight(title: String, transcript: String, sentiment: Double?, recordedAt: Date? = nil,
                        context: CompanionContext = .init(), cloud: CloudAI.Configuration?? = .none,
                        session: URLSession = .shared, audio: AudioClipInput? = nil) async -> NoteInsight {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let crisis = mentionsCrisis(text)
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        var failure: String?
        var transient = false
        guard !text.isEmpty else { return basicInsight(transcript: text, sentiment: sentiment) }

        #if canImport(FoundationModels)
        // With a recording to listen to, the cloud model goes first: Apple's model can't hear audio.
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, cloud?.preferOverApple != true, audio == nil || cloud == nil {
            if var insight = try? await aiInsight(title: title, transcript: text, recordedAt: recordedAt, context: context) {
                insight.needsSupport = insight.needsSupport || crisis
                return insight
            }
        }
        #endif
        if let cloud {
            do {
                let client = CloudAI(configuration: cloud, session: session)
                var insight: NoteInsight
                do {
                    insight = try await cloudInsight(title: title, transcript: text, recordedAt: recordedAt, context: context,
                                                     client: client, audio: audio)
                } catch where audio != nil && !(error is CancellationError) {
                    // If the recording can't be sent or heard, reflect on the words alone.
                    insight = try await cloudInsight(title: title, transcript: text, recordedAt: recordedAt, context: context, client: client)
                }
                insight.needsSupport = insight.needsSupport || crisis
                return insight
            } catch is CancellationError {
                failure = "Reflection was cancelled."
                transient = true
            } catch {
                failure = "\(cloud.provider.name): \(error.localizedDescription)"
                transient = (error as? CloudAIError)?.isTemporary == true
            }
        }
        var basic = basicInsight(transcript: text, sentiment: sentiment)
        if transient { basic.retryLater = true }
        basic.needsSupport = crisis
        basic.fallbackReason = failure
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
    static func weekReflection(notes: [VoiceNote], memories: [String] = [], checkIns: [CheckIn] = [], cloud: CloudAI.Configuration?? = .none,
                               session: URLSession = .shared) async -> String? {
        guard !notes.isEmpty || !checkIns.isEmpty else { return nil }
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        let ordered = notes.sorted { $0.recordedAt < $1.recordedAt }
        let lines = ordered.suffix(cloud == nil ? 14 : 40).map { note -> String in
            let day = note.recordedAt.formatted(.dateTime.weekday(.wide).hour())
            let mood = note.mood != .unassigned ? note.mood.rawValue : (note.insight?.suggestedMood?.rawValue).map { "maybe \($0)" } ?? "no mood"
            let gist = note.insight?.isDeep == true ? note.insight!.summary : String(note.transcript.prefix(cloud == nil ? 300 : 1_200))
            return "- \(day), \(mood): \(gist)"
        }
        let weekInstructions = instructions + """

            You are now looking back over the person's recent voice notes and quick daily check-ins \
            (a mood plus energy, sleep, stress and connection rated 1 to 5; for stress, higher is harder). In 3 to 6 short sentences, \
            speaking to them as "you", gently describe patterns in how they've felt and what keeps coming up, \
            name one thing that seemed to help, and end with one kind, open question for the week ahead. \
            Do not list every note. Plain text only, no headings or bullet points.
            """
        let known = CompanionContext(memories: Array(memories.suffix(cloud == nil ? 25 : 60))).prompt
        let now = Date()
        let checkInLines = checkIns.sorted { $0.date < $1.date }.suffix(14).map { "- " + $0.line(relativeTo: now) }
        var prompt = known
        if !lines.isEmpty { prompt += "My recent notes:\n" + lines.joined(separator: "\n") + "\n\n" }
        if !checkInLines.isEmpty { prompt += "My check-ins this week:\n" + checkInLines.joined(separator: "\n") }
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, cloud?.preferOverApple != true {
            if let reply = try? await LanguageModelSession(instructions: weekInstructions).respond(to: prompt).content { return reply }
        }
        #endif
        guard let cloud else { return nil }
        return try? await CloudAI(configuration: cloud, session: session).chat(system: weekInstructions, user: prompt, json: false, maxTokens: 1_500)
    }

    // MARK: Cloud model

    /// Asks the cloud model for the same reflection Apple's model writes, as JSON, and validates every field.
    static func cloudInsight(title: String, transcript: String, recordedAt: Date?, context: CompanionContext,
                             client: CloudAI, audio: AudioClipInput? = nil) async throws -> NoteInsight {
        var prompt = notePrompt(title: title, transcript: transcript, recordedAt: recordedAt, context: context, limit: 24_000)
        var system = instructions + "\n\n" + cloudFormat
        if let audio {
            prompt += "\nThe recording itself is attached" + (audio.partial ? " (the first \(Int(audio.seconds / 60)) minutes or so)." : ".")
            system += "\n\n" + listenGuide
        }
        // The in-depth breakdown comes in the same reply: one request per note instead of two, which
        // doubles how many notes fit in the free tier's per-minute limit.
        let reply = try await client.chat(system: system + "\n\n" + combinedDetailsFormat, user: prompt, json: true,
                                          maxTokens: 4_000, audio: audio?.wav)
        if let object = CloudAI.jsonObject(in: reply), var insight = try? parseCloudInsight(object, model: client.configuration.displayName) {
            if let details = parseDetails(object, transcript: transcript) { insight.apply(details) }
            return insight
        }
        // A long reply occasionally comes back broken; the shorter one (details fetched separately) is the fallback.
        let short = try await client.chat(system: system, user: prompt, json: true, maxTokens: 2_500, audio: audio?.wav)
        guard let object = CloudAI.jsonObject(in: short) else { throw CloudAIError.unreadable }
        return try parseCloudInsight(object, model: client.configuration.displayName)
    }

    /// The details keys, asked for alongside the reading (see `detailsFormat` for the separate request).
    static let combinedDetailsFormat = """
        Also include these keys in the same JSON object, reading the note the way a careful person would if \
        asked to analyse it in depth: everything that was said, who and what it involved, what happened.
        """ + "\n" + detailsKeys

    static let detailsKeys = """
        {
          "story": "a full account of what you talked about, in the order it came up, in 3 to 7 sentences (60 to 140 words; fewer for a short note). Keep the specifics: names, places, events, numbers, what happened, what you decided, what you are unsure about. Address the person as you. Plain retelling, no interpretation or advice.",
          "threads": [{"topic": "2 to 5 words naming one subject, e.g. Deadline at work", "gist": "one sentence, at most 18 words: the heart of what you said about it", "points": ["2 to 4 specifics behind the gist that it doesn't already say, each under 22 words: what happened, who was involved, what you think, what's undecided"], "quote": "4 to 15 words copied exactly from the transcript, from where this subject comes up", "feeling": "one lowercase feeling word that went with it, or empty if it was neutral"}],
          "takeaway": "1 or 2 sentences, at most 40 words, on the most important thing to take from this note: a gentle insight about what seems to matter to you here, not a summary and not a to-do list. Starting with \\"You\\" is fine.",
          "quotes": ["2 or 3 phrases copied exactly, word for word, from the transcript (6 to 25 words each) that carried the most feeling or meaning. Copy them exactly; do not fix grammar or join separate sentences."],
          "intentions": ["0 to 3 things you said you would do, decided, or want to change, each under 12 words and making sense on its own (say who or what it is about), as you put them (\\"Call Maya on Sunday\\"). Only what you actually said; usually none."],
          "ask": "one open question to you, at most 14 words, that this note leaves unanswered and you could answer out loud. About something specific you said. Never yes or no, never advice"
        }
        Give each distinct subject its own thread, in the order they came up: usually 2 to 5, one for a note about one thing, \
        never more than 6. Write gists and points about "you" ("You haven't told Sam yet"), never with I, me or my. \
        For a very short or practical note, use fewer threads, points and quotes rather than padding.
        """

    static func parseCloudInsight(_ object: [String: Any], model: String) throws -> NoteInsight {
        func text(_ key: String) -> String {
            let t = (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.prefix(1).uppercased() + t.dropFirst()
        }
        let summary = text("summary")
        guard !summary.isEmpty else { throw CloudAIError.unreadable }
        let moodName = text("mood").lowercased()
        let feelings = ((object["feelings"] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && $0.count <= 40 }
        let support: Bool
        switch object["needs_support"] ?? object["needsSupport"] {
        case let flag as Bool: support = flag
        case let flag as String: support = flag.lowercased() == "true"
        case let flag as NSNumber: support = flag.boolValue
        default: support = false
        }
        let remember = ((object["remember"] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let people = parsePeople(object["people"])
        let situations = ((object["situations"] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return NoteInsight(summary: summary,
                           suggestedMood: Mood(rawValue: moodName).flatMap { $0 == .unassigned ? nil : $0 },
                           feelings: Array(feelings.prefix(4)),
                           observation: text("observation"),
                           question: "",
                           needsSupport: support, source: .cloudAI, model: model,
                           learned: Array(remember.prefix(3)), situations: Array(situations.prefix(2)),
                           heard: (object["heard"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 },
                           title: cleanTitle(object["title"] as? String),
                           feelingMix: NoteInsight.parseMix(object["feeling_mix"]),
                           people: people,
                           arc: cleanArc(object["arc"] as? String))
    }

    /// "Tense -> calmer" or "tense, then calmer" becomes "tense → calmer"; a single word or nothing means it stayed level.
    static func cleanArc(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let parts = raw.replacingOccurrences(of: "->", with: "→").replacingOccurrences(of: ", then ", with: "→")
            .replacingOccurrences(of: " then ", with: "→")
            .split(separator: "→").map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased() }
            .filter { !$0.isEmpty && $0.count <= 20 }
        guard parts.count >= 2 else { return nil }
        return parts.prefix(4).joined(separator: " → ")
    }

    /// People from a cloud reply: [{"name", "relation"}] or ["Maya (sister)"]. Missing means none.
    static func parsePeople(_ value: Any?) -> [PersonMention] {
        var result: [PersonMention] = []
        for item in (value as? [Any]) ?? [] {
            let person: PersonMention?
            if let dict = item as? [String: Any] {
                person = PersonMention.make(name: dict["name"] as? String ?? "", relation: dict["relation"] as? String)
            } else {
                person = (item as? String).flatMap(PersonMention.parse)
            }
            if let person, !result.contains(where: { $0.name.lowercased() == person.name.lowercased() }) { result.append(person) }
        }
        return Array(result.prefix(8))
    }

    static let peopleGuide = """
        Everyone the person talks about in this note, other than themselves: their name if they said one \
        ("Maya"), otherwise a short role ("Mom", "Manager", "Roommate"). Add how they're related to the person \
        if it's said or already known ("sister", "friend", "coworker"). Only someone in particular: never a pronoun \
        ("he", "her") and never unnamed strangers or groups ("two girls", "some guy", "friends"); a family role like \
        "Grandparents" is fine. A role only counts when it's a real person in their life right now or before \
        ("my girlfriend said"), never someone they wish for, imagine or talk about in general ("I want a girlfriend", \
        "when I have kids", "a good boss"). If it's clearly someone already known, spell their name the same way. Leave it empty if nobody is mentioned.
        """

    /// Just the people in a transcript, for notes reflected on before Afterword kept track of people.
    static func people(in transcript: String, known: [String] = [], cloud: CloudAI.Configuration?? = .none,
                       session: URLSession = .shared) async -> [PersonMention]? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        let system = """
            You list the people mentioned in a voice journal entry. \(peopleGuide) \
            Reply with only a JSON object: {"people": [{"name": "...", "relation": "..."}]}.
            """
        var user = ""
        if !known.isEmpty { user += "What I already know about my life:\n" + known.suffix(40).map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
        user += "Transcript:\n\"\"\"\n\(text.prefix(8_000))\n\"\"\""
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, cloud?.preferOverApple != true,
           let reply = try? await LanguageModelSession(instructions: system).respond(to: user).content,
           let object = CloudAI.jsonObject(in: reply) {
            return parsePeople(object["people"])
        }
        #endif
        guard let cloud,
              let reply = try? await CloudAI(configuration: cloud, session: session).chat(system: system, user: user, json: true, maxTokens: 800, effort: "minimal"),
              let object = CloudAI.jsonObject(in: reply) else { return nil }
        return parsePeople(object["people"])
    }

    /// The note plus everything the companion knows, as one prompt.
    static func notePrompt(title: String, transcript: String, recordedAt: Date?, context: CompanionContext, limit: Int) -> String {
        var prompt = context.prompt
        prompt += "This voice note:\nTitle: \(title)\n"
        if let recordedAt {
            prompt += "Recorded: \(recordedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute()))\n"
        }
        prompt += "Transcript:\n\"\"\"\n\(transcript.prefix(limit))\n\"\"\"\n"
        prompt += VoiceSignals.prompt(context.voice)
        return prompt
    }

    static let titleGuide = "a 2 to 5 word heading for this entry, like a journal title: specific, in sentence case, no date, no quotes, no ending punctuation, e.g. Nerves before the presentation"

    /// A heading from the model, tidied: no quotes or trailing punctuation, a sensible length, first letter capitalised.
    static func cleanTitle(_ raw: String?) -> String? {
        guard var t = raw?.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”‘’.")))
            , !t.isEmpty, t.count <= 60 else { return nil }
        t = t.prefix(1).uppercased() + t.dropFirst()
        return t
    }

    /// A heading for a note and how its feelings divide, from its transcript alone, for notes reflected on
    /// before Afterword asked for these. Nil if no model is available.
    static func titleAndMix(for transcript: String, feelings: [String], cloud: CloudAI.Configuration?? = .none,
                            session: URLSession = .shared) async -> (title: String?, mix: [FeelingShare]?)? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        let system = """
            You name entries in a private voice journal and judge how their feelings divide. Reply with only a JSON object: \
            {"title": "\(titleGuide)", "feeling_mix": [{"feeling": "...", "percent": 50}]}. \
            For feeling_mix use exactly these feelings: \(feelings.joined(separator: ", ")); give each roughly the share \
            of the note it took up, adding up to 100.
            """
        let user = "Transcript:\n\"\"\"\n\(text.prefix(6_000))\n\"\"\""
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, cloud?.preferOverApple != true,
           let reply = try? await LanguageModelSession(instructions: system).respond(to: user).content,
           let object = CloudAI.jsonObject(in: reply) {
            return (cleanTitle(object["title"] as? String), NoteInsight.parseMix(object["feeling_mix"]))
        }
        #endif
        guard let cloud,
              let reply = try? await CloudAI(configuration: cloud, session: session).chat(system: system, user: user, json: true, maxTokens: 400, effort: "minimal"),
              let object = CloudAI.jsonObject(in: reply) else { return nil }
        return (cleanTitle(object["title"] as? String), NoteInsight.parseMix(object["feeling_mix"]))
    }

    /// The longer read on one note: a takeaway, the points it covered and the lines that mattered most.
    struct Details: Equatable {
        var takeaway: String
        var keyPoints: [String]
        var quotes: [String]
        var intentions: [String] = []
        var story: String = ""
        var threads: [NoteThread] = []
        var ask: String = ""
    }

    static let detailsSystem = """
        You are Afterword, a warm, calm reflection companion inside a private voice journal. You are reading one \
        voice note to pull out what matters in it. You are not a therapist: never diagnose or give medical advice. \
        Stay close to what the person actually said and never invent events or feelings. Speak to them as "you".
        """
    static let detailsFormat = """
        Read it the way a careful person would if asked to analyse this voice note in depth: everything that \
        was said, who and what it involved, what happened, what you think and feel about each part.

        Reply with only a JSON object using exactly these keys:
        """ + "\n" + detailsKeys

    /// Writes the takeaway, key points and quotes for one note. Quotes that aren't really in the transcript are dropped.
    static func details(for transcript: String, title: String, cloud: CloudAI.Configuration?? = .none,
                        session: URLSession = .shared) async -> Details? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, cloud?.preferOverApple != true {
            let user = "Title: \(title)\nTranscript:\n\"\"\"\n\(text.prefix(5_000))\n\"\"\""
            if let result = try? await LanguageModelSession(instructions: detailsSystem)
                .respond(to: user, generating: GeneratedDetails.self).content {
                return clean(Details(takeaway: result.takeaway, keyPoints: result.keyPoints, quotes: result.quotes,
                                     intentions: result.intentions, story: result.story,
                                     threads: result.threads.map { NoteThread(topic: $0.topic, detail: $0.gist, points: $0.points) }, ask: result.ask),
                             transcript: text)
            }
        }
        #endif
        guard let cloud else { return nil }
        let user = "Title: \(title)\nTranscript:\n\"\"\"\n\(text.prefix(24_000))\n\"\"\""
        guard let reply = try? await CloudAI(configuration: cloud, session: session)
                .chat(system: detailsSystem + "\n\n" + detailsFormat, user: user, json: true, maxTokens: 3_500),
              let object = CloudAI.jsonObject(in: reply) else { return nil }
        return parseDetails(object, transcript: text)
    }

    static func parseDetails(_ object: [String: Any], transcript: String) -> Details? {
        func list(_ key: String) -> [String] { (object[key] as? [Any] ?? []).compactMap { $0 as? String } }
        let takeaway = (object["takeaway"] as? String) ?? ""
        let threads = (object["threads"] as? [Any] ?? []).compactMap { item -> NoteThread? in
            guard let dict = item as? [String: Any] else { return nil }
            return NoteThread(topic: dict["topic"] as? String ?? "", detail: (dict["gist"] ?? dict["detail"]) as? String ?? "",
                              points: (dict["points"] as? [Any])?.compactMap { $0 as? String },
                              quote: dict["quote"] as? String, feeling: dict["feeling"] as? String)
        }
        return clean(Details(takeaway: takeaway, keyPoints: list("key_points"), quotes: list("quotes"),
                             intentions: list("intentions"), story: object["story"] as? String ?? "", threads: threads,
                             ask: object["ask"] as? String ?? ""),
                     transcript: transcript)
    }

    static func clean(_ raw: Details, transcript: String) -> Details? {
        func tidy(_ s: String) -> String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*\"“”")))
            return t.prefix(1).uppercased() + t.dropFirst()
        }
        let takeaway = tidy(raw.takeaway)
        // Only words the person really said: a quote must be found in the transcript.
        let quotes = raw.quotes.map(tidy).filter { !$0.isEmpty && QuoteFinder.contains($0, in: transcript) }.prefix(3)
        // Models sometimes fill an empty list with "None" or "Nothing stated"; that's no intention at all.
        let intentions = raw.intentions.map(tidy).filter { !$0.isEmpty && !isPlaceholder($0) }.prefix(3)
        let story = raw.story.trimmingCharacters(in: .whitespacesAndNewlines)
        let threads = raw.threads.map { thread in
            let quote = thread.quote.map(tidy).flatMap { QuoteFinder.contains($0, in: transcript) ? $0 : nil }
            let feeling = thread.feeling?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return NoteThread(topic: tidy(thread.topic), detail: tidy(thread.detail),
                              points: (thread.points ?? []).map(tidy).filter { !$0.isEmpty && !isPlaceholder($0) }.prefix(5).map { $0 },
                              quote: quote, feeling: feeling.flatMap { FeelingColor.area(of: $0) == nil ? nil : $0 })
        }
            .filter { !$0.topic.isEmpty && !$0.detail.isEmpty && $0.topic.count <= 50 }
            .reduce(into: [NoteThread]()) { kept, thread in
                if !kept.contains(where: { $0.topic.lowercased() == thread.topic.lowercased() }) { kept.append(thread) }
            }.prefix(6)
        // The topics' gists stand in for the short points search and backups use, so the AI isn't asked twice.
        let listed = raw.keyPoints.map(tidy).filter { !$0.isEmpty }
        let points = (listed.isEmpty ? threads.map(\.gist) : listed).prefix(6)
        guard !takeaway.isEmpty || !points.isEmpty || !story.isEmpty else { return nil }
        return Details(takeaway: takeaway, keyPoints: Array(points), quotes: Array(quotes), intentions: Array(intentions),
                       story: story, threads: Array(threads), ask: cleanQuestion(raw.ask))
    }

    /// A question short enough to read at a glance, or nothing.
    static func cleanQuestion(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”")))
        guard t.hasSuffix("?"), t.count >= 8, t.count <= 120 else { return "" }
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    static func isPlaceholder(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return ["none", "nothing", "n/a", "na", "no", "nil", "null"].contains(t)
            || ["nothing ", "none ", "no intention", "no plans", "not stated", "not mentioned", "no specific"].contains { t.hasPrefix($0) }
    }

    /// How to use the recording when the model can hear it.
    static let listenGuide = """
        You can also hear the recording. Listen to how they sound, not just what they say: tone, energy, \
        warmth or flatness, tension, sighs, laughter, crying, a shaky or tight voice, hesitations, rushing, \
        sarcasm. Let what you hear inform the feelings and mood alongside their words, but their words come first \
        and a voice can mislead (tiredness, a cold, a noisy room). Add one more key to the JSON, "heard": one or two \
        short, tentative sentences on how they sounded, to "you", e.g. "Your voice sounded tired but warmer when you \
        talked about your sister." Describe only what is clearly audible; if nothing stands out, say so simply. \
        The rough on-device measurements may disagree with what you hear; trust your ears for tone and the \
        measurements only as a comparison with their usual.
        """

    /// What's worth remembering, shared by both models.
    static let rememberGuide = """
        Lasting facts the person shared that would help you understand them in future notes: people in their life \
        and who they are, ongoing situations, goals, what helps them, what drains them, what matters to them. \
        Write each as a short third-person statement, e.g. "Has a sister, Maya, who lives in Lisbon" or \
        "Running helps them reset after hard days". Only things they actually said, never guesses, diagnoses \
        or passing details. Not temporary circumstances (where they are this month, a cold, an exam next week): \
        those are situations. Skip anything already in what you know. Usually zero or one; at most three.
        """

    /// Circumstances that are true now but will change, remembered with a date so they can expire.
    static let situationGuide = """
        Circumstances that are true for the person right now but will change: where they are or are travelling, \
        a job search, an illness or injury, an upcoming exam or move, a recent breakup. Short third-person \
        present tense, e.g. "Is travelling in Japan" or "Is waiting to hear back about a job offer". If something \
        you knew has changed (they're back home, they got the job), write the new situation. Usually none; at most two.
        """

    /// Merges overlapping memories into a shorter list, or nil when no model is available.
    static func consolidate(_ memories: [String], cloud: CloudAI.Configuration?? = .none, session: URLSession = .shared) async -> [String]? {
        let cloud: CloudAI.Configuration? = cloud ?? CloudAI.Configuration.current()
        let system = """
            You maintain a private list of lasting facts about a person, used by their journaling companion. \
            Merge duplicates and overlapping facts, keep names and specifics, drop anything trivial or outdated by a \
            newer fact, and keep at most 40 facts. Reply with only a JSON object: {"facts": ["...", "..."]}.
            """
        let user = "Current facts:\n" + memories.map { "- \($0)" }.joined(separator: "\n")
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable, cloud?.preferOverApple != true,
           let reply = try? await LanguageModelSession(instructions: system).respond(to: user).content,
           let facts = CloudAI.jsonObject(in: reply)?["facts"] as? [String], !facts.isEmpty {
            return facts
        }
        #endif
        guard let cloud,
              let reply = try? await CloudAI(configuration: cloud, session: session).chat(system: system, user: user, json: true, maxTokens: 3_000),
              let facts = CloudAI.jsonObject(in: reply)?["facts"] as? [String], !facts.isEmpty else { return nil }
        return facts
    }

    private static let cloudFormat = """
        Read the whole transcript carefully before answering; voice notes ramble, and the most important \
        feeling is often near the end or said in passing. Notice shifts in feeling within the note.

        Reply with only a JSON object, no other text, using exactly these keys:
        {
          "title": "\(titleGuide)",
          "summary": "what the note is about, in one plain sentence of at most 24 words, starting with \\"You\\". Just the gist, no interpretation.",
          "mood": "the one mood that fits best overall: one of happy, excited, calm, sad, anxious, frustrated. Pick the strongest one even when feelings are blended; use mixed only if two opposite moods are truly equal",
          "feelings": ["up to 4 feelings the person expressed or clearly implied, each one or two plain lowercase words"],
          "feeling_mix": [{"feeling": "one of the feelings above", "percent": "roughly how much of the note it took up; all add up to 100"}],
          "arc": "how the feeling moved from start to end, as 2 or 3 plain words joined by arrows, e.g. \\"tense → calmer\\" or \\"flat → hopeful → tired\\". Empty string if it stayed level.",
          "observation": "worth noticing: ONE thing they might not see themselves, in 2 or 3 sentences, at most 70 words, naming the specific moment or words it comes from. A mirror, not advice: a contrast between their words and their voice, something they repeated or skipped past, a shift, or a link to an earlier note that genuinely fits. Grounded in what they said. No praise, no reassurance, no questions, no suggestions.",
          "needs_support": true only if they express thoughts of suicide, self-harm, or being in danger, otherwise false,
          "remember": ["0 to 3 new lasting facts worth remembering, as described below"],
          "situations": ["0 to 2 current circumstances that will change, as described below"],
          "people": [{"name": "Maya", "relation": "sister"}]
        }

        People: \(peopleGuide)

        What to remember: \(rememberGuide)

        Situations: \(situationGuide)

        If you know things about me from earlier notes, use them the way a friend who has been listening would: \
        connect this note to what came before only where it genuinely fits ("this sounds like the pressure you \
        described last week"), and notice progress or recurring patterns. Never invent history.
        """

    private static let instructions = """
        You are Afterword, a thoughtful mirror inside a private voice journal. You don't chat, cheer, \
        advise or try to be a friend: you reflect back what the person said and how they sounded, more \
        clearly than they could see it themselves. Calm, plain and specific, never gushing. \
        You are not a therapist or doctor: never diagnose, never give medical or medication advice, \
        and never claim certainty about someone's feelings. \
        Stay close to what the person actually said: do not invent problems, worries or feelings \
        they did not express or clearly imply. If a note is neutral or practical, say so simply. \
        Use plain, everyday words and speak to the person as "you". Be brief.

        \(VoiceSignals.guide)
        """

    #if canImport(FoundationModels)
    @available(iOS 26, *)
    private static func aiInsight(title: String, transcript: String, recordedAt: Date?, context: CompanionContext) async throws -> NoteInsight {
        let session = LanguageModelSession(instructions: instructions + """

            If you know things about the person from earlier notes, connect this note to them only where it \
            genuinely fits, like a friend who has been listening. Never invent history.
            """)
        // Apple's model has a small context window, so keep the background brief.
        var brief = context
        brief.memories = Array(brief.memories.suffix(25)); brief.recent = Array(brief.recent.suffix(3)); brief.related = Array(brief.related.prefix(2))
        let prompt = notePrompt(title: title, transcript: transcript, recordedAt: recordedAt, context: brief, limit: 5_000)
        let result = try await session.respond(to: prompt, generating: GeneratedInsight.self).content
        return NoteInsight(
            summary: result.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            suggestedMood: Mood(rawValue: result.mood.lowercased()).flatMap { $0 == .unassigned ? nil : $0 },
            feelings: Array(result.feelings.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }.prefix(3)),
            observation: result.observation.trimmingCharacters(in: .whitespacesAndNewlines),
            question: "",
            needsSupport: result.needsSupport, source: .onDeviceAI, model: "Apple Intelligence",
            learned: Array(result.remember.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(3)),
            situations: Array(result.situations.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(2)),
            title: cleanTitle(result.title),
            feelingMix: zip(result.feelings, result.feelingPercents).map { FeelingShare(feeling: $0.lowercased(), share: Double($1)) }
                .filter { $0.share > 0 }.nilIfEmpty,
            people: parsePeople(result.people),
            arc: cleanArc(result.arc))
    }
    #endif
}

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
struct GeneratedThread {
    @Guide(description: "Two to five words naming the subject, e.g. Deadline at work.")
    var topic: String
    @Guide(description: "One sentence, at most 18 words: the heart of what the person said about this subject. Speak to them as you.")
    var gist: String
    @Guide(description: "One to four specifics about this same subject that the gist doesn't already say, each under 22 words, about \"you\".", .maximumCount(4))
    var points: [String]
}

@available(iOS 26, *)
@Generable
struct GeneratedDetails {
    @Guide(description: "A full account of what the person talked about, in order, in 3 to 7 sentences, keeping names, events and specifics. Speak to them as you. No advice.")
    var story: String
    @Guide(description: "Each distinct subject the note covered, in the order they came up.", .maximumCount(5))
    var threads: [GeneratedThread]
    @Guide(description: "One or two sentences, at most 40 words: the most important thing to take from this note, a gentle insight about what seems to matter to the person. Not a summary or a to-do list.")
    var takeaway: String
    @Guide(description: "Three to five short points, each under 16 words, on the specific things the person talked about: events, people by name, decisions, worries, plans, in the order they came up. Short phrases about \"you\" (\"Called your sister on the way back\"), never with I, me or my.", .maximumCount(5))
    var keyPoints: [String]
    @Guide(description: "Two or three phrases copied exactly, word for word, from the transcript, 6 to 25 words each, that carried the most feeling or meaning.", .maximumCount(3))
    var quotes: [String]
    @Guide(description: "Zero to three things the person said they would do, decided, or want to change, each under 12 words, as they put it. Usually none.", .maximumCount(3))
    var intentions: [String]
    @Guide(description: "One open question to the person, at most 14 words, that the note leaves unanswered, about something specific they said. Never yes or no, never advice.")
    var ask: String
}

@available(iOS 26, *)
@Generable
struct GeneratedInsight {
    @Guide(description: Companion.titleGuide)
    var title: String
    @Guide(description: "What the note is about, in one plain sentence of at most 24 words, starting with \"You\". Just the gist.")
    var summary: String
    @Guide(description: "The one mood that fits best overall. Pick the strongest even when feelings are blended; mixed only if two opposite moods are truly equal.",
           .anyOf(["happy", "excited", "calm", "sad", "anxious", "frustrated", "mixed"]))
    var mood: String
    @Guide(description: "Up to three feelings the person expressed or clearly implied, each one or two plain words, e.g. \"relieved\", \"left out\". Fewer is fine; leave it empty if none are clear.", .maximumCount(3))
    var feelings: [String]
    @Guide(description: "For each feeling above, in the same order, roughly what percent of the note it took up. They add up to 100.", .maximumCount(3))
    var feelingPercents: [Int]
    @Guide(description: "How the feeling moved from start to end, as two or three plain words joined by arrows, e.g. \"tense → calmer\". Empty if it stayed level.")
    var arc: String
    @Guide(description: "One thing the person might not see themselves, in two or three sentences, at most 70 words, naming the moment or words it comes from: something repeated or skipped past, a shift, or a link to an earlier note. A mirror, not advice; no praise, reassurance or questions.")
    var observation: String
    @Guide(description: "True only if the person expresses thoughts of suicide, self-harm, or being in danger.")
    var needsSupport: Bool
    @Guide(description: Companion.rememberGuide, .maximumCount(3))
    var remember: [String]
    @Guide(description: Companion.situationGuide, .maximumCount(2))
    var situations: [String]
    @Guide(description: Companion.peopleGuide + " Write each as \"Name (relation)\" or just \"Name\".", .maximumCount(6))
    var people: [String]
}
#endif
