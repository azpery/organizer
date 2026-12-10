import AVFoundation
import FluidAudio
import Speech
import SwiftUI

// MARK: - Model

/// A recorded meeting: two audio tracks (microphone + computer sound), the transcript and its summary.
struct Meeting: Identifiable, Codable, Hashable {
    enum Status: String, Codable { case recording, processing, ready, failed }

    struct Segment: Identifiable, Codable, Hashable {
        var id: String = UUID().uuidString
        /// Speaker key: `me` (microphone), `others` (computer sound) or `others-n` once voices are told apart.
        var speaker: String
        var start: Double
        var end: Double
        /// What was said, as recognised (see `Fillers.clean` for the tidied version).
        var text: String
    }

    var id: String = UUID().uuidString
    var title: String
    /// The title was generated (date or calendar event): the summary may replace it with a better one.
    var autoTitle = true
    var startedAt: Date = Date()
    var duration: Double = 0
    var labels: [String] = []
    var taskId: String? = nil
    var status: Status = .recording
    var error: String? = nil
    var warning: String? = nil
    var language: String = Meeting.defaultLanguage
    var segments: [Segment] = []
    /// Display names of the speakers, by key.
    var speakers: [String: String] = [:]
    var summary: String = ""
    var noteId: String? = nil
    var micFile: String? = nil
    var systemFile: String? = nil
    var updatedAt: Date = Date()
    /// Tasks created from the actions of the summary: action text → task id.
    var actionTasks: [String: String]? = nil
    /// Heading of this meeting's section in the "open points" note (to replace it when the summary changes).
    var openPointsHeading: String? = nil

    /// Ollama model used for meeting summaries; empty = the app's model (Réglages › Ollama).
    static var summaryModel: String { UserDefaults.standard.string(forKey: "meeting.summaryModel") ?? "" }

    /// Bullets of the summary section whose heading starts with one of these words.
    private func bullets(under headings: [String]) -> [String] {
        var out: [String] = []
        var inside = false
        for line in summary.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#") {
                let h = t.trimmingCharacters(in: CharacterSet(charactersIn: "# *:")).lowercased()
                inside = headings.contains { h.hasPrefix($0) }
            } else if inside, let r = t.range(of: #"^([-*•]|\d+[.)])\s+"#, options: .regularExpression) {
                let item = String(t[r.upperBound...]).replacingOccurrences(of: "**", with: "")
                    .replacingOccurrences(of: #"^\[[ xX]\]\s*"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                let low = item.lowercased()
                let none = ["aucun", "aucune", "none", "no action", "no open", "n/a", "rien"].contains { low.hasPrefix($0) }
                if !item.isEmpty, !none { out.append(item) }
            }
        }
        return out
    }

    /// Actions decided during the meeting ("qui : quoi"), read from the summary.
    var actions: [String] { bullets(under: ["action", "à faire", "todo", "to do", "next step", "prochaines étapes"]) }
    /// Questions left unanswered, read from the summary.
    var openPoints: [String] { bullets(under: ["points ouverts", "point ouvert", "questions ouvertes", "open point", "open question", "open issue"]) }

    static var defaultLanguage: String {
        let v = UserDefaults.standard.string(forKey: "meeting.language") ?? ""
        return v.isEmpty ? "fr-FR" : v
    }
    static let languages: [(id: String, name: String)] = [
        ("fr-FR", "Français"), ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("es-ES", "Español"), ("de-DE", "Deutsch"), ("it-IT", "Italiano"),
    ]

    /// Speaker keys in order of first appearance.
    var speakerKeys: [String] {
        var out: [String] = []
        for s in segments where !out.contains(s.speaker) { out.append(s.speaker) }
        return out
    }

    func name(of speaker: String) -> String {
        if let n = speakers[speaker]?.trimmingCharacters(in: .whitespaces), !n.isEmpty { return n }
        if speaker == "me" { return Profile.firstName ?? "Moi" }
        if speaker == "others" { return "Interlocuteur" }
        return "Interlocuteur \(speaker.replacingOccurrences(of: "others-", with: ""))"
    }

    /// "42 s", "25 min", "1 h 05".
    static func length(_ t: Double) -> String { t < 60 ? "\(Int(t.rounded())) s" : Fmt.short(t) }

    static func clock(_ t: Double) -> String {
        let s = Int(t.rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// What is shown for a recognised text: vocabulary corrected, verbal tics removed on demand.
    static func shown(_ text: String, clean: Bool) -> String {
        Vocabulary.apply(clean ? Fillers.clean(text) : text)
    }

    /// "Name : text" lines, one per turn.
    func transcript(clean: Bool, timestamps: Bool = false) -> String {
        segments.compactMap { s in
            let text = Self.shown(s.text, clean: clean)
            guard !text.isEmpty else { return nil }
            return (timestamps ? "[\(Self.clock(s.start))] " : "") + "\(name(of: s.speaker)) : \(text)"
        }.joined(separator: "\n")
    }

    /// The whole meeting as a Markdown note.
    func markdown(clean: Bool = true) -> String {
        var out = "> Réunion du \(Fmt.longDay(startedAt)) à \(Fmt.time(startedAt)) · \(Self.length(duration))"
        let names = speakerKeys.map(name(of:))
        if !names.isEmpty { out += " · " + names.joined(separator: ", ") }
        out += "\n\n"
        if !summary.isEmpty { out += Vocabulary.apply(summary).trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" }
        out += "## Transcription\n\n"
        for s in segments {
            let text = Self.shown(s.text, clean: clean)
            guard !text.isEmpty else { continue }
            out += "**\(name(of: s.speaker))** · \(Self.clock(s.start))\n\n\(text)\n\n"
        }
        return out
    }
}

// MARK: - Verbal tics

/// Removes hesitations and verbal tics (« euh », « du coup », « en fait », repeated words…) without rewriting the sentence.
enum Fillers {
    private static func regex(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }

    private static let rules: [(NSRegularExpression, String)] = [
        // Hesitations (French + English), with the commas around them.
        (regex(#"[,\s]*\b(?:e+u+h+|h+e+u+|hu+m+|h+m+|m+h+|bah|ben|beh|um+|uh+|uhm+|erm+)\b[,…]*"#), " "),
        // Tics.
        (regex(#"[,\s]*\b(?:du coup|en fait|en gros|tu vois|tu sais|vous voyez|vous savez|j'ai envie de dire|comment dire|on va dire|you know|I mean)\b,?"#), " "),
        (regex(#"[,\s]*(?<!\b(?:ce|un|le|du|de|quel|même|son|mon|ton|leur|chaque|tout)\s)\bgenre\b(?!\s+d[e'’]),?"#), " "),
        (regex(#",?\s*\bquoi(?=\s*[,.!…]|\s*$)"#), ""),
        (regex(#"\b(voilà)(?:[,\s]+voilà\b)+"#), "$1"),
        // Stammering: « je je je pense », « c'est c'est » (but « nous nous », « vous vous » are real French).
        (regex(#"\b(?!(?:nous|vous)\b)([\p{L}'’]+)(?:[,\s]+\1\b)+"#), "$1"),
        // Tidy up.
        (regex(#"\s+([,.…])"#), "$1"),
        (regex(#",(?:\s*,)+"#), ","),
        (regex(#",\s*([.!?…])"#), "$1"),
        (regex(#"\s{2,}"#), " "),
        (regex(#"^[\s,]+"#), ""),
    ]

    static func clean(_ text: String) -> String {
        var s = text
        for (re, template) in rules {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // Sentences start with a capital letter again once their first word is gone.
        var out = ""
        var capitalize = true
        for ch in s {
            if capitalize, ch.isLetter { out += ch.uppercased(); capitalize = false }
            else { out.append(ch) }
            if ".!?".contains(ch) { capitalize = true } else if !ch.isWhitespace, ch.isLetter || ch.isNumber { capitalize = false }
        }
        return out
    }
}

// MARK: - Vocabulary

/// Words the speech model gets wrong (a product name heard as two common words…), with their right spelling.
/// The recognised text stays stored as is: corrections apply wherever it is read, so a new entry
/// fixes every past meeting too. The right spellings are also given to the speech model and to the summary.
enum Vocabulary {
    struct Entry: Codable, Hashable, Identifiable {
        var id = UUID().uuidString
        /// What the transcription wrote; several variants separated by commas.
        var heard = ""
        var correct = ""
    }

    static let key = "meeting.vocabulary"
    private static let lock = NSLock()
    private static var cache: (raw: String, rules: [(NSRegularExpression, String)])?

    static func decode(_ raw: String) -> [Entry] {
        (try? JSONDecoder().decode([Entry].self, from: Data(raw.utf8))) ?? []
    }

    static func encode(_ entries: [Entry]) -> String {
        (try? JSONEncoder().encode(entries)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    static var entries: [Entry] {
        get { decode(UserDefaults.standard.string(forKey: key) ?? "") }
        set { UserDefaults.standard.set(encode(newValue), forKey: key) }
    }

    /// The right spellings, without duplicates.
    static var terms: [String] {
        var seen = Set<String>()
        return entries.map { $0.correct.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Whole words only, whatever the case; longest variants first (« tout canot » before « canot »).
    private static func rules(for raw: String) -> [(NSRegularExpression, String)] {
        lock.lock(); defer { lock.unlock() }
        if let cache, cache.raw == raw { return cache.rules }
        var pairs: [(String, String)] = []
        for e in decode(raw) {
            let correct = e.correct.trimmingCharacters(in: .whitespaces)
            guard !correct.isEmpty else { continue }
            for variant in e.heard.split(separator: ",") {
                let v = variant.trimmingCharacters(in: .whitespaces)
                if !v.isEmpty, v != correct { pairs.append((v, correct)) }
            }
        }
        let rules = pairs.sorted { $0.0.count > $1.0.count }.compactMap { heard, correct -> (NSRegularExpression, String)? in
            let words = heard.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "'" || $0 == "’" })
                .map { NSRegularExpression.escapedPattern(for: String($0)) }
            guard !words.isEmpty,
                  let re = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])"# + words.joined(separator: #"[\s\-'’]+"#) + #"(?![\p{L}\p{N}])"#,
                                                    options: [.caseInsensitive]) else { return nil }
            return (re, NSRegularExpression.escapedTemplate(for: correct))
        }
        cache = (raw, rules)
        return rules
    }

    static func apply(_ text: String) -> String {
        let rules = rules(for: UserDefaults.standard.string(forKey: key) ?? "")
        guard !rules.isEmpty, !text.isEmpty else { return text }
        var s = text
        for (re, template) in rules {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        return s
    }
}

// MARK: - Transcription (on device)

enum MeetingTranscriber {
    struct Word { var text: String; var start: Double; var end: Double }
    struct Utterance { var speaker = ""; var text: String; var start: Double; var end: Double }

    static var isAvailable: Bool {
        if #available(macOS 26, *) { return SpeechTranscriber.isAvailable }
        return false
    }

    @available(macOS 26, *)
    private enum Engine {
        /// Apple's full transcription model (best quality).
        case speech(SpeechTranscriber)
        /// The dictation model, usually already on the Mac: used until the full model is downloaded.
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let t): t
            case .dictation(let t): t
            }
        }
    }

    @available(macOS 26, *)
    private static func speechEngine(language: String) async -> SpeechTranscriber? {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else { return nil }
        return SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    @available(macOS 26, *)
    private static func dictationEngine(language: String) async -> DictationTranscriber? {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else { return nil }
        return DictationTranscriber(locale: locale, preset: .timeIndexedLongDictation)
    }

    /// A model is ready when nothing is left to install for it.
    @available(macOS 26, *)
    private static func isInstalled(_ module: any SpeechModule) async -> Bool {
        guard await AssetInventory.status(forModules: [module]) != .unsupported else { return false }
        do { return try await AssetInventory.assetInstallationRequest(supporting: [module]) == nil } catch { return false }
    }

    /// The best engine that can run right now for this language.
    @available(macOS 26, *)
    private static func readyEngine(language: String) async -> Engine? {
        if let s = await speechEngine(language: language), await isInstalled(s) { return .speech(s) }
        if let d = await dictationEngine(language: language), await isInstalled(d) { return .dictation(d) }
        return nil
    }

    /// Makes sure a speech model of the language is on this Mac.
    /// The full model is downloaded once (a few minutes); meanwhile the dictation model is used when it is there.
    static func prepare(language: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard #available(macOS 26, *) else {
            throw APIError(501, "La transcription sur l'appareil demande macOS 26 ou plus récent.")
        }
        guard let speech = await speechEngine(language: language) else {
            if await readyEngine(language: language) != nil { return }
            throw APIError(400, "Langue non prise en charge par la transcription sur l'appareil : \(language)")
        }
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [speech]) else { return }
        if case .dictation = await readyEngine(language: language) {
            // Usable right away: let the full model arrive in the background for the next transcription.
            Task.detached { try? await request.downloadAndInstall() }
            return
        }
        let download = request.progress
        let ticker = Task {
            while !Task.isCancelled {
                progress(download.fractionCompleted)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        defer { ticker.cancel() }
        do {
            try await request.downloadAndInstall()
        } catch {
            throw APIError(503, "Téléchargement du modèle de langue impossible (\(error.localizedDescription)). Vérifie la connexion puis relance la transcription.")
        }
    }

    /// True when only the dictation model is available for now (lower quality than the full model).
    static func usesFallback(language: String) async -> Bool {
        guard #available(macOS 26, *) else { return false }
        if case .dictation = await readyEngine(language: language) { return true }
        return false
    }

    @available(macOS 26, *)
    private static func words(of text: AttributedString, range: CMTimeRange, into words: inout [Word]) {
        for run in text.runs {
            let piece = String(text[run.range].characters)
            if let time = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] {
                words.append(Word(text: piece, start: time.start.seconds, end: time.end.seconds))
            } else if !words.isEmpty {
                words[words.count - 1].text += piece
            } else if !piece.trimmingCharacters(in: .whitespaces).isEmpty {
                words.append(Word(text: piece, start: range.start.seconds, end: range.end.seconds))
            }
        }
    }

    /// Transcribes one audio file on the device (Apple speech models).
    static func transcribe(_ url: URL, language: String, progress: @escaping @Sendable (Double) -> Void) async throws -> [Word] {
        guard #available(macOS 26, *) else {
            throw APIError(501, "La transcription sur l'appareil demande macOS 26 ou plus récent.")
        }
        guard let engine = await readyEngine(language: language) else {
            throw APIError(503, "Aucun modèle de transcription installé pour \(language).")
        }
        let file = try AVAudioFile(forReading: url)
        let total = max(Double(file.length) / file.fileFormat.sampleRate, 1)
        let analyzer = SpeechAnalyzer(modules: [engine.module])
        // Hint for the speech model: names it should expect (it may ignore them; `Vocabulary.apply` fixes the rest).
        let terms = Vocabulary.terms
        if !terms.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = terms
            try? await analyzer.setContext(context)
        }

        let collector = Task { () -> [Word] in
            var words: [Word] = []
            switch engine {
            case .speech(let transcriber):
                for try await result in transcriber.results where result.isFinal {
                    Self.words(of: result.text, range: result.range, into: &words)
                    progress(min(result.range.end.seconds / total, 1))
                }
            case .dictation(let transcriber):
                for try await result in transcriber.results where result.isFinal {
                    Self.words(of: result.text, range: result.range, into: &words)
                    progress(min(result.range.end.seconds / total, 1))
                }
            }
            return words
        }
        do {
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw error
        }
        return try await collector.value
    }

    /// Groups words into utterances: a new one when the speaker changes, after a pause,
    /// or at the end of a sentence once it is long enough.
    static func utterances(from words: [Word], speaker: (Word) -> String) -> [Utterance] {
        var out: [Utterance] = []
        var current: Utterance?
        for w in words {
            let who = speaker(w)
            guard var c = current else { current = Utterance(speaker: who, text: w.text, start: w.start, end: w.end); continue }
            let pause = w.start - c.end
            let sentenceEnd = c.text.trimmingCharacters(in: .whitespaces).last.map { ".!?…".contains($0) } ?? false
            if who != c.speaker || pause > 0.9 || (sentenceEnd && c.end - c.start > 6) {
                out.append(c)
                current = Utterance(speaker: who, text: w.text, start: w.start, end: w.end)
            } else {
                c.text += w.text
                c.end = max(c.end, w.end)
                current = c
            }
        }
        if let current { out.append(current) }
        return out.map { Utterance(speaker: $0.speaker, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), start: $0.start, end: $0.end) }
            .filter { !$0.text.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces)).isEmpty }
    }

    private static func wordSet(_ s: String) -> Set<String> {
        Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 })
    }

    /// Interleaves the two tracks (utterances already carry their speaker) into speaker turns.
    /// Without headphones the microphone also hears the others: those echoes are dropped from "me".
    static func merge(mic: [Utterance], system: [Utterance]) -> [Meeting.Segment] {
        let mine = mic.filter { m in
            let words = wordSet(m.text)
            guard words.count >= 3 else { return true }
            let heard = system.filter { $0.end > m.start - 2 && $0.start < m.end + 2 }.reduce(into: Set<String>()) { $0.formUnion(wordSet($1.text)) }
            return Double(words.intersection(heard).count) / Double(words.count) < 0.6
        }
        let all = (mine + system).sorted { $0.start < $1.start }
        var out: [Meeting.Segment] = []
        for u in all {
            let speaker = u.speaker
            if var last = out.last, last.speaker == speaker, u.start - last.end < 4, last.end - last.start < 75 {
                last.text += " " + u.text
                last.end = max(last.end, u.end)
                out[out.count - 1] = last
            } else {
                out.append(Meeting.Segment(speaker: speaker, start: u.start, end: u.end, text: u.text))
            }
        }
        return out
    }
}

// MARK: - Who speaks (on device)

/// Tells the voices of the computer track apart (FluidAudio, CoreML models downloaded on first use).
enum SpeakerDiarizer {
    struct Turn { var speaker: String; var start: Double; var end: Double }

    static func turns(in url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [Turn] {
        let manager = OfflineDiarizerManager()
        try await manager.prepareModels()
        let result = try await manager.process(url) { done, total in progress(total > 0 ? Double(done) / Double(total) : 0) }
        return result.segments
            .map { Turn(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds)) }
            .sorted { $0.start < $1.start }
    }

    /// Gives each word the voice heard at that moment: keys `others-1`, `others-2`… by order of appearance
    /// (plain `others` when there is a single voice).
    static func label(_ words: [MeetingTranscriber.Word], with turns: [Turn]) -> [String] {
        guard !turns.isEmpty else { return words.map { _ in "others" } }
        var raw: [String] = words.map { w in
            let mid = (w.start + w.end) / 2
            if let t = turns.first(where: { $0.start <= mid && mid <= $0.end }) { return t.speaker }
            return turns.min { abs(($0.start + $0.end) / 2 - mid) < abs(($1.start + $1.end) / 2 - mid) }!.speaker
        }
        // A voice that only says a couple of words is a detection glitch: give them to the neighbour.
        let counts = Dictionary(raw.map { ($0, 1) }, uniquingKeysWith: +)
        let real = Set(counts.filter { $0.value >= 4 }.keys)
        if !real.isEmpty {
            for i in raw.indices where !real.contains(raw[i]) {
                raw[i] = raw[..<i].last(where: real.contains) ?? raw[i...].first(where: real.contains) ?? raw[i]
            }
        }
        var order: [String] = []
        for r in raw where !order.contains(r) { order.append(r) }
        guard order.count > 1 else { return words.map { _ in "others" } }
        return raw.map { "others-\(order.firstIndex(of: $0)! + 1)" }
    }
}

// MARK: - Summary (Ollama)

enum MeetingSummary {
    private static let format = """
    Réponds en Markdown, dans la langue de la transcription, avec exactement cette structure :
    TITRE: <titre court de la réunion, 3 à 7 mots, sans guillemets>
    ## Résumé
    <3 à 6 phrases : de quoi on a parlé et ce qu'il faut retenir>
    ## Décisions
    - <décision> (ou « Aucune décision. »)
    ## Actions
    - <qui> : <quoi> (échéance si elle est mentionnée) (ou « Aucune action. »)
      Une puce par action et par personne. N'oublie aucun engagement pris (« je m'en occupe », « je t'envoie », « je le fais jeudi »…).
    ## Points ouverts
    - <question restée sans réponse> (ou « Aucun. »)
    N'invente rien : uniquement ce qui est dit dans la transcription. Pas d'introduction, pas de conclusion.
    """

    /// Returns the Markdown summary and a suggested title.
    static func generate(for meeting: Meeting) async throws -> (summary: String, title: String?) {
        let transcript = meeting.transcript(clean: true, timestamps: false)
        guard !transcript.isEmpty else { throw APIError(400, "Transcription vide : rien à résumer.") }
        let who = "La transcription est celle d'une réunion enregistrée par \(Profile.who), noté « \(meeting.name(of: "me")) »."
        // Roughly 3 characters per token, leaving room for the prompt and the answer.
        let budget = max(6_000, (Ollama.contextSize - 1_800) * 3)
        var material = transcript
        if transcript.count > budget {
            // Too long for one pass: detailed notes per part, then the summary of the notes.
            var notes: [String] = []
            let parts = chunks(of: transcript, size: budget)
            for (i, part) in parts.enumerated() {
                let n = try await Ollama.chat(
                    system: "Tu prends des notes de réunion fidèles et concises. \(who) Liste en puces tout ce qui compte dans cet extrait : sujets, arguments, décisions, actions (avec qui), chiffres, dates, questions ouvertes. N'invente rien.",
                    user: "Extrait \(i + 1)/\(parts.count) :\n\n\(part)", model: Meeting.summaryModel)
                notes.append("### Partie \(i + 1)\n\(n)")
            }
            material = notes.joined(separator: "\n\n")
        }
        let terms = Vocabulary.terms
        let spelling = terms.isEmpty ? "" : "\nNoms propres et termes à écrire exactement ainsi : \(terms.joined(separator: ", "))."
        let answer = try await Ollama.chat(
            system: "Tu rédiges le compte rendu d'une réunion. \(who)\(spelling)\n\(format)",
            user: (transcript.count > budget ? "Notes prises pendant la réunion :\n\n" : "Transcription :\n\n") + material,
            model: Meeting.summaryModel)
        var title: String?
        var lines = answer.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { $0.uppercased().hasPrefix("TITRE") || $0.uppercased().hasPrefix("TITLE") }) {
            let raw = lines[i].split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            let t = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"«»*#"))
            if !t.isEmpty { title = String(t.prefix(80)) }
            lines.remove(at: i)
        }
        return (Vocabulary.apply(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)), title.map(Vocabulary.apply))
    }

    private static func chunks(of text: String, size: Int) -> [String] {
        var out: [String] = []
        var current = ""
        for line in text.components(separatedBy: "\n") {
            if !current.isEmpty, current.count + line.count > size { out.append(current); current = "" }
            current += line + "\n"
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

// MARK: - Store

extension Store {
    var recordingsDir: URL {
        let dir = supportDir.appendingPathComponent("recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func meeting(_ id: String?) -> Meeting? {
        guard let id else { return nil }
        return meetings.first { $0.id == id }
    }

    @discardableResult
    func upsertMeeting(_ meeting: Meeting) -> Meeting {
        var m = meeting
        m.updatedAt = Date()
        do { try db.saveJSON("meetings", m) } catch { lastError = "\(error)" }
        if let i = meetings.firstIndex(where: { $0.id == m.id }) { meetings[i] = m } else { meetings.append(m) }
        meetings.sort { $0.startedAt > $1.startedAt }
        return m
    }

    func audioFiles(of m: Meeting) -> [URL] {
        [m.micFile, m.systemFile].compactMap { $0 }.map { recordingsDir.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func audioSize(of m: Meeting) -> Int64 {
        audioFiles(of: m).reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func deleteAudio(of id: String) {
        guard var m = meeting(id) else { return }
        for url in audioFiles(of: m) { try? FileManager.default.removeItem(at: url) }
        m.micFile = nil
        m.systemFile = nil
        upsertMeeting(m)
    }

    /// Deletes the meeting and its audio; the note created from it is kept.
    func deleteMeeting(_ id: String) {
        if let m = meeting(id) { for url in audioFiles(of: m) { try? FileManager.default.removeItem(at: url) } }
        try? db.delete(table: "meetings", id: id)
        meetings.removeAll { $0.id == id }
    }

    /// Creates the note of the meeting (summary + transcript), or refreshes it.
    @discardableResult
    func saveMeetingNote(_ id: String) -> Note? {
        guard var m = meeting(id) else { return nil }
        var note = self.note(m.noteId) ?? Note(title: "")
        note.title = "Réunion · \(m.title)"
        note.body = m.markdown()
        note.labels = m.labels
        note.taskId = m.taskId
        if m.noteId == nil { note.createdAt = m.startedAt }
        let saved = upsertNote(note)
        if m.noteId != saved.id { m.noteId = saved.id; upsertMeeting(m) }
        return saved
    }
}

// MARK: - Actions → tasks, open points → note

extension Store {
    static let openPointsTitle = "Points ouverts des réunions"

    /// The task created from this action, if it still exists.
    /// (When the summary is regenerated the wording changes a little: a close match counts,
    /// but only against a former wording, never against another action of the current summary.)
    func task(forAction action: String, of m: Meeting) -> TaskItem? {
        guard let map = m.actionTasks, !map.isEmpty else { return nil }
        if let exact = task(map[action]) { return exact }
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 3 })
        }
        func score(_ a: Set<String>, _ b: Set<String>) -> Double {
            Double(a.intersection(b).count) / Double(max(min(a.count, b.count), 1))
        }
        let wanted = words(action)
        guard wanted.count >= 2 else { return nil }
        // Only the wordings that left the summary can stand for this action; the others
        // already have their own line (two actions often share "Camille : envoyer … (échéance : …)").
        let current = m.actions
        let unlinked = current.filter { task(map[$0]) == nil }
        let best = map.compactMap { key, id -> (Double, String, TaskItem)? in
            guard !current.contains(key), let t = task(id) else { return nil }
            return (score(wanted, words(key)), key, t)
        }.max { $0.0 < $1.0 }
        guard let best, best.0 >= 0.6 else { return nil }
        // A former wording stands for one action only: the closest of those still without a task.
        let former = words(best.1)
        let closest = unlinked.max { score(words($0), former) < score(words($1), former) }
        return closest == action ? best.2 : nil
    }

    /// Turns an action of the summary into a task (same facets as the meeting, « À faire »).
    @discardableResult
    func createTask(fromAction action: String, meeting id: String) -> TaskItem? {
        guard var m = meeting(id) else { return nil }
        if let existing = task(forAction: action, of: m) { return existing }
        // "Qui : quoi" → the task is the "quoi" when it is mine, else the owner stays in the title.
        let wording = Vocabulary.apply(action)
        var title = wording
        if let colon = wording.range(of: ":"), wording.distance(from: wording.startIndex, to: colon.lowerBound) <= 30 {
            let who = wording[..<colon.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()
            let mine = [m.name(of: "me").lowercased(), "moi", "me", (Profile.firstName ?? "").lowercased()].filter { !$0.isEmpty }
            if mine.contains(who) { title = wording[colon.upperBound...].trimmingCharacters(in: .whitespaces) }
        }
        var t = TaskItem(title: title.prefix(1).uppercased() + title.dropFirst())
        t.status = .todo
        t.labels = m.labels
        t.projectId = task(m.taskId)?.projectId
        t.notes = "Action décidée pendant la réunion « \(m.title) » du \(Fmt.date(m.startedAt))."
        let saved = upsertTask(t, syncToJira: false)
        m.actionTasks = (m.actionTasks ?? [:]).merging([action: saved.id]) { _, new in new }
        upsertMeeting(m)
        return saved
    }

    var openPointsNote: Note? { note(UserDefaults.standard.string(forKey: "meeting.openPointsNote")) }

    /// Keeps the dedicated note of open points up to date: one section per meeting, the most recent first.
    func syncOpenPoints(of id: String) {
        guard var m = meeting(id) else { return }
        let points = m.openPoints
        guard !points.isEmpty || m.openPointsHeading != nil else { return }
        var note = openPointsNote ?? Note(title: Self.openPointsTitle)
        var lines = note.body.components(separatedBy: "\n")
        if let old = m.openPointsHeading, let start = lines.firstIndex(of: old) {
            let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") } ?? lines.count
            lines.removeSubrange(start..<end)
        }
        var heading: String?
        if !points.isEmpty {
            let h = "## \(m.title) · \(Fmt.date(m.startedAt))"
            heading = h
            lines = [h, ""] + points.map { "- \($0)" } + [""] + lines
        }
        note.body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        for l in m.labels where !note.labels.contains(l) { note.labels.append(l) }
        let saved = upsertNote(note)
        UserDefaults.standard.set(saved.id, forKey: "meeting.openPointsNote")
        m.openPointsHeading = heading
        upsertMeeting(m)
    }
}

// MARK: - Recording and processing

/// Drives the recording of a meeting, then its transcription and summary.
@MainActor
final class MeetingCenter: ObservableObject {
    static let shared = MeetingCenter()

    @Published private(set) var recordingId: String?
    @Published private(set) var recordingSince: Date?
    @Published private(set) var micLevel: Float = 0
    @Published private(set) var systemLevel: Float = 0
    /// The computer's sound is not being captured (permission…).
    @Published private(set) var warning: String?
    /// The computer's sound is not captured in the current recording.
    @Published private(set) var systemMissing = false
    /// What is being done for each meeting in progress ("Transcription du micro… 40 %").
    @Published private(set) var stage: [String: String] = [:]

    private var recorder: MeetingRecorder?
    private var processing: Set<String> = []
    private var meter: Timer?
    private var store: Store { Store.shared }

    var isRecording: Bool { recordingId != nil }
    func isBusy(_ id: String) -> Bool { stage[id] != nil }

    /// Title proposed for a new recording: the calendar event in progress (or about to start), else the date.
    func suggestedTitle(at date: Date = Date()) -> String {
        if let e = store.todayEvents.first(where: { !$0.allDay && $0.start.addingTimeInterval(-600) <= date && date < $0.end }) {
            return e.title
        }
        return "Réunion du \(Fmt.date(date)) à \(Fmt.time(date))"
    }

    /// Meetings left "recording" or "processing" by a previous run of the app.
    func recoverInterrupted() {
        for var m in store.meetings where (m.status == .recording || m.status == .processing) && m.id != recordingId && stage[m.id] == nil {
            m.status = .failed
            m.error = "Traitement interrompu (l'app a été fermée). Relance la transcription."
            if m.duration == 0, let url = store.audioFiles(of: m).first, let f = try? AVAudioFile(forReading: url) {
                m.duration = Double(f.length) / f.fileFormat.sampleRate
            }
            store.upsertMeeting(m)
        }
    }

    @discardableResult
    func start(title: String? = nil, labels: [String]? = nil, taskId: String? = nil, language: String? = nil,
               microphone: String? = nil) async throws -> Meeting {
        guard !isRecording else { throw APIError(409, "Un enregistrement est déjà en cours.") }
        let custom = title?.trimmingCharacters(in: .whitespaces) ?? ""
        var m = Meeting(title: custom.isEmpty ? suggestedTitle() : custom)
        m.autoTitle = custom.isEmpty
        m.labels = labels ?? Array(store.activeFacets).sorted()
        m.taskId = taskId
        if let language, !language.isEmpty { m.language = language }
        m.micFile = "\(m.id)-micro.wav"
        m.systemFile = "\(m.id)-ordinateur.wav"
        let recorder = MeetingRecorder(micURL: store.recordingsDir.appendingPathComponent(m.micFile!),
                                       systemURL: store.recordingsDir.appendingPathComponent(m.systemFile!),
                                       microphone: microphone ?? Microphones.selected)
        recordingId = m.id // reserved while permissions are being asked
        do {
            try await recorder.start()
        } catch {
            recordingId = nil
            await recorder.stop()
            try? FileManager.default.removeItem(at: recorder.micURL)
            try? FileManager.default.removeItem(at: recorder.systemURL)
            throw error
        }
        self.recorder = recorder
        m.startedAt = Date()
        recordingSince = m.startedAt
        warning = [recorder.microphoneFallback ? "Le micro choisi n'est pas branché : le micro par défaut du système est utilisé." : nil,
                   recorder.systemWarning].compactMap { $0 }.joined(separator: " ")
        if warning?.isEmpty == true { warning = nil }
        m.warning = warning
        systemMissing = recorder.systemWarning != nil
        if systemMissing { m.systemFile = nil }
        let saved = store.upsertMeeting(m)
        meter = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let r = self.recorder else { return }
                self.micLevel = r.micLevel
                self.systemLevel = r.systemLevel
                if !self.systemMissing, let w = r.systemWarning { self.systemMissing = true; self.warning = [self.warning, w].compactMap { $0 }.joined(separator: " ") }
            }
        }
        return saved
    }

    /// Stops the recording and starts the transcription in the background.
    @discardableResult
    func stop() async -> Meeting? {
        guard let id = recordingId, let recorder else { return nil }
        meter?.invalidate()
        meter = nil
        self.recorder = nil
        stage[id] = "Fin de l'enregistrement…"
        let length = await recorder.stop()
        recordingId = nil
        recordingSince = nil
        micLevel = 0
        systemLevel = 0
        guard var m = store.meeting(id) else { stage[id] = nil; return nil }
        m.duration = length
        m.status = .processing
        m.warning = recorder.systemWarning ?? m.warning
        // A track that stayed silent from start to end is not worth transcribing.
        if m.systemFile != nil, !recorder.systemHasSound {
            m.warning = m.warning ?? "Aucun son n'est sorti de l'ordinateur pendant l'enregistrement : seul le micro est transcrit."
        }
        warning = nil
        systemMissing = false
        let saved = store.upsertMeeting(m)
        Task { await process(id) }
        return saved
    }

    /// Transcribes both tracks, then summarises. Can be run again on a meeting whose audio is still there.
    func process(_ id: String) async {
        guard var m = store.meeting(id), !processing.contains(id) else { return }
        processing.insert(id)
        defer { processing.remove(id) }
        m.status = .processing
        m.error = nil
        store.upsertMeeting(m)
        do {
            stage[id] = "Préparation du modèle de langue…"
            try await MeetingTranscriber.prepare(language: m.language) { [weak self] p in
                Task { @MainActor in
                    guard let self, self.stage[id] != nil else { return }
                    self.stage[id] = "Téléchargement du modèle de langue (une seule fois)… \(Int(p * 100)) %"
                }
            }
            let fallback = await MeetingTranscriber.usesFallback(language: m.language)
            var tracks: [String: [MeetingTranscriber.Word]] = [:]
            var systemURL: URL?
            for (key, file, label) in [("me", m.micFile, "du micro"), ("others", m.systemFile, "du son de l'ordinateur")] {
                guard let file else { continue }
                let url = store.recordingsDir.appendingPathComponent(file)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                if key == "others" { systemURL = url }
                stage[id] = "Transcription \(label)…"
                tracks[key] = try await MeetingTranscriber.transcribe(url, language: m.language) { [weak self] p in
                    Task { @MainActor in
                        guard let self, self.stage[id] != nil else { return }
                        self.stage[id] = "Transcription \(label)… \(Int(p * 100)) %"
                    }
                }
            }
            guard !tracks.isEmpty else { throw APIError(404, "Fichiers audio introuvables : impossible de transcrire.") }
            // Several people may speak through the computer: tell their voices apart.
            let systemWords = tracks["others"] ?? []
            var voices = systemWords.map { _ in "others" }
            var voiceWarning: String?
            if let systemURL, systemWords.count >= 8 {
                stage[id] = "Reconnaissance des voix (modèles téléchargés au premier usage)…"
                do {
                    let turns = try await SpeakerDiarizer.turns(in: systemURL) { [weak self] p in
                        Task { @MainActor in
                            guard let self, self.stage[id] != nil else { return }
                            self.stage[id] = "Reconnaissance des voix… \(Int(p * 100)) %"
                        }
                    }
                    voices = SpeakerDiarizer.label(systemWords, with: turns)
                } catch {
                    voiceWarning = "Voix des interlocuteurs non distinguées (\(error.localizedDescription))."
                }
            }
            let voiceOf = Dictionary(zip(systemWords.indices, voices), uniquingKeysWith: { a, _ in a })
            var index = -1
            let system = MeetingTranscriber.utterances(from: systemWords) { _ in index += 1; return voiceOf[index] ?? "others" }
            let mic = MeetingTranscriber.utterances(from: tracks["me"] ?? []) { _ in "me" }
            m = store.meeting(id) ?? m
            m.segments = MeetingTranscriber.merge(mic: mic, system: system)
            if let voiceWarning { m.warning = [m.warning, voiceWarning].compactMap { $0 }.joined(separator: " ") }
            m.status = .ready
            let note = "Transcrit avec le modèle de dictée, moins précis : le modèle complet se télécharge en arrière-plan. Relance la transcription plus tard pour un meilleur résultat."
            let other = m.warning?.replacingOccurrences(of: note, with: "").trimmingCharacters(in: .whitespaces) ?? ""
            m.warning = [other, fallback ? note : ""].filter { !$0.isEmpty }.joined(separator: " ")
            if m.warning?.isEmpty == true { m.warning = nil }
            if m.segments.isEmpty { m.error = "Aucune parole détectée dans l'enregistrement." }
            store.upsertMeeting(m)
        } catch {
            m = store.meeting(id) ?? m
            m.status = .failed
            m.error = (error as? APIError)?.message ?? error.localizedDescription
            store.upsertMeeting(m)
            stage[id] = nil
            return
        }
        stage[id] = nil
        if !m.segments.isEmpty { await summarize(id) }
        store.saveMeetingNote(id)
        store.toast = "✓ Réunion transcrite : \(store.meeting(id)?.title ?? m.title)"
    }

    /// (Re)generates the summary with Ollama. The transcript stays available if Ollama is off.
    func summarize(_ id: String) async {
        guard let m = store.meeting(id), stage[id] == nil else { return }
        stage[id] = "Résumé en cours…"
        defer { stage[id] = nil }
        do {
            let result = try await MeetingSummary.generate(for: m)
            guard var fresh = store.meeting(id) else { return }
            fresh.summary = result.summary
            fresh.error = nil
            if fresh.autoTitle, let t = result.title { fresh.title = t; fresh.autoTitle = false }
            store.upsertMeeting(fresh)
            store.syncOpenPoints(of: id)
            if fresh.noteId != nil { store.saveMeetingNote(id) }
        } catch {
            guard var fresh = store.meeting(id) else { return }
            fresh.error = "Résumé non généré : " + ((error as? APIError)?.message ?? error.localizedDescription)
            store.upsertMeeting(fresh)
        }
    }
}
