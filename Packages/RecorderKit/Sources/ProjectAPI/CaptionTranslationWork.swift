// SPDX-License-Identifier: GPL-3.0-or-later
import Analysis
import Editing
import Foundation
import ProjectFormat
import Transcription

/// What `translateCaptions` comes to on a document (subtítulos traducidos design): the translation of its captions,
/// worked out before any step, by the API without the app (`TomaProject`) and by the app through its control socket
/// (`ControlHandling`), which then put it with `CaptionCommands.setTranslation`.
///
/// - **Checked first**, in both modes: a document without a transcript is `refused`; a `language` that is not one, or of
///   the transcript's own language (the same `languageCode`), is `invalidCommand`; a `script` of 1 to `scriptLimit`
///   paragraphs, none with an empty `said`, or `invalidCommand`. A `caption` longer than `TranslatedSegment.textLimit`
///   characters is cut, with a warning.
/// - **Without a script**, the sentences of the words kept in the sequence (`TranslationUnits`) are translated on this Mac
///   in one batch, each a segment `by: device`. The translator is asked first whether it has the pair: `notAvailable`
///   before macOS 26 (no translator), for a pair it could download, and for one it does not translate; it never
///   downloads a language.
/// - **With a script**, its paragraphs are found in what is said (`ScriptCaptionAlignment`, `outOfRange` when too long to
///   align), their captions segments `by: script`; one not heard gives a warning. What is said outside them, in sentences
///   of 3 words or more, is translated on this Mac as above (`by: device`), with a warning that says how many words; when
///   the Mac cannot, they have no captions and a warning says why. Without such sentences the translator is not asked.
/// - The segments are sorted by their take's place in the transcript and their start, never overlapping in a take, each
///   text trimmed and held to `TranslatedSegment.textLimit` (with a warning), at most `CaptionTranslation.segmentLimit`
///   (more is `outOfRange`): a translation `DocumentRules` takes. None at all is `refused`: no caption would come of it.
/// - `language` is kept as BCP 47 (`Locale.identifier(.bcp47)`), `from` is the transcript's language.
public enum CaptionTranslationWork {
    /// The most paragraphs a script has.
    public static let scriptLimit = 2000
    /// The words of a paragraph a warning quotes.
    static let quotedWords = 6

    /// The translation the command asks for, worked out on `document` (its output as `timeMap` plays it), and the
    /// warnings of what it left out, a sentence each in English. Off the main actor: aligning a long script is seconds.
    @concurrent public static func translation(
        language: String, script: [ScriptCaption]?, document: EditDocument, timeMap: TimeMap,
        translator: (any CaptionTranslator)?
    ) async throws(APIError) -> (translation: CaptionTranslation, warnings: [String]) {
        let (from, to) = try languages(language, of: document)
        var warnings: [String] = []
        var segments: [TranslatedSegment]
        if let script {
            let script = try checked(script, warnings: &warnings)
            segments = try await scriptSegments(
                script, document: document, timeMap: timeMap, translator: translator, from: from, to: to, warnings: &warnings)
        } else {
            let units = TranslationUnits.sentences(of: document, timeMap: timeMap)
            guard !units.isEmpty else { throw APIError(.refused, "translateCaptions: the sequence has no words to translate") }
            guard units.count <= CaptionTranslation.segmentLimit else { throw tooMany }
            if let unavailable = await unavailability(of: translator, from: from, to: to) { throw unavailable }
            segments = try await deviceSegments(units, translator: translator, from: from, to: to)
        }
        segments = tidied(segments, in: document, warnings: &warnings)
        guard !segments.isEmpty else {
            throw APIError(
                .refused,
                "translateCaptions: no caption would come of it" + (warnings.isEmpty ? "" : ": " + warnings.joined(separator: "; ")))
        }
        guard segments.count <= CaptionTranslation.segmentLimit else { throw tooMany }
        return (CaptionTranslation(from: from, language: to, segments: segments), warnings)
    }

    // MARK: - Checks

    /// The transcript's language and `language` as BCP 47, checked.
    static func languages(_ language: String, of document: EditDocument) throws(APIError) -> (from: String, to: String) {
        guard let transcript = document.transcript else {
            throw APIError(.refused, "translateCaptions: the project has no transcript; transcribe it first")
        }
        let given = language.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = Locale(identifier: given).identifier(.bcp47)
        guard !given.isEmpty, to != "und", let code = Locale.Language(identifier: to).languageCode else {
            throw APIError(.invalidCommand, "translateCaptions: language is a language in BCP 47, such as en or pt-BR")
        }
        let from = transcript.language
        guard !from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError(.refused, "translateCaptions: the transcript does not say its language; transcribe it again")
        }
        if Locale.Language(identifier: from).languageCode == code {
            throw APIError(.invalidCommand, "the captions are already in \(to)")
        }
        return (from, to)
    }

    /// `script` checked, each caption held to `TranslatedSegment.textLimit` characters (a warning for each one cut).
    static func checked(_ script: [ScriptCaption], warnings: inout [String]) throws(APIError) -> [ScriptCaption] {
        guard (1...scriptLimit).contains(script.count) else {
            throw APIError(.invalidCommand, "translateCaptions: script has from 1 to \(scriptLimit) paragraphs")
        }
        var held: [ScriptCaption] = []
        for (index, paragraph) in script.enumerated() {
            // What is said, without its cue marks: a `said` of only marks (`[[inicio]]`) says nothing.
            guard !ScriptCues.lenient(paragraph.said).display.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw APIError(.invalidCommand, "translateCaptions: paragraph \(index + 1) of the script has an empty said")
            }
            var paragraph = paragraph
            if paragraph.caption.count > TranslatedSegment.textLimit {
                paragraph.caption = String(paragraph.caption.prefix(TranslatedSegment.textLimit))
                warnings.append(
                    "the caption of paragraph \(index + 1) is longer than \(TranslatedSegment.textLimit) characters: it was cut")
            }
            held.append(paragraph)
        }
        return held
    }

    // MARK: - The script

    /// The segments of `script`'s paragraphs heard, and those this Mac translates of what is said outside them.
    private static func scriptSegments(
        _ script: [ScriptCaption], document: EditDocument, timeMap: TimeMap, translator: (any CaptionTranslator)?,
        from: String, to: String, warnings: inout [String]
    ) async throws(APIError) -> [TranslatedSegment] {
        let alignment: ScriptCaptionAlignment
        do {
            alignment = try ScriptCaptionAlignment.align(script, document: document, timeMap: timeMap)
        } catch {
            throw APIError(.outOfRange, "translateCaptions: the script or the transcript is too long to align")
        }
        for index in alignment.unheard {
            warnings.append("paragraph \(index + 1) was not heard: \"\(quoted(script[index].said))\"")
        }
        var segments = alignment.segments
        // What is sent to be translated, without the filler words: what the warning counts, and nothing sent says nothing.
        let leftovers = withoutFillers(alignment.leftovers, language: from)
        guard !leftovers.isEmpty else { return segments }
        let words = leftovers.reduce(0) { $0 + $1.words }
        let counted = words == 1 ? "1 word outside the script" : "\(words) words outside the script"
        do throws(APIError) {
            if let unavailable = await unavailability(of: translator, from: from, to: to) { throw unavailable }
            segments += try await deviceSegments(leftovers, translator: translator, from: from, to: to)
            warnings.append("\(counted) \(words == 1 ? "was" : "were") translated on this Mac")
        } catch {
            if Task.isCancelled { throw error }
            // The script's captions stay: an empty result is refused with this reason (`translation`).
            if alignment.segments.isEmpty { throw error }
            warnings.append("\(counted) \(words == 1 ? "has" : "have") no captions: \(error.message)")
        }
        return segments
    }

    /// The first `quotedWords` words of what a paragraph says, without its cue marks; `…` after them when it says more.
    static func quoted(_ said: String) -> String {
        let words = ScriptCues.lenient(said).display.split(whereSeparator: { $0.isWhitespace })
        let quoted = words.prefix(quotedWords).joined(separator: " ")
        return words.count > quotedWords ? quoted + "…" : quoted
    }

    // MARK: - This Mac

    /// Why `translator` cannot translate `from` into `to` now, as the error `translateCaptions` gives; `nil` when it can.
    /// It never downloads a language.
    static func unavailability(of translator: (any CaptionTranslator)?, from: String, to: String) async -> APIError? {
        guard let translator else { return APIError(.notAvailable, "translating captions needs macOS 26") }
        switch await translator.status(from: from, to: to) {
        case .installed: return nil
        case .downloadable: return notOnThisMac(from: from, to: to)
        case .unsupported: return APIError(.notAvailable, "this Mac does not translate \(from) to \(to)")
        }
    }

    private static func notOnThisMac(from: String, to: String) -> APIError {
        APIError(
            .notAvailable,
            "the translation from \(from) to \(to) is not on this Mac: download it in "
                + "System Settings ▸ General ▸ Language & Region ▸ Translation Languages")
    }

    /// `text` (words joined by spaces) without the filler words of `language` (`TranscriptCommands.isFiller`). The end of
    /// a sentence that a filler carried (`eh.`) goes to the word before it, so the sentence still ends there.
    static func withoutFillers(_ text: String, language: String) -> String {
        var kept: [String] = []
        for word in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            guard TranscriptCommands.isFiller(word, language: language) else {
                kept.append(word)
                continue
            }
            let ending = String(word.reversed().prefix { ".?!…".contains($0) }.reversed())
            if !ending.isEmpty, let last = kept.last, !".?!…,;:".contains(last.last ?? " ") {
                kept[kept.count - 1] = last + ending
            }
        }
        return kept.joined(separator: " ")
    }

    /// `units` with their filler words (`fillers-1`, "eh", "um"…) left out, so they never come back as words ("eh" →
    /// "and"); a unit of fillers only is dropped.
    static func withoutFillers(_ units: [TranslationUnit], language: String) -> [TranslationUnit] {
        units.compactMap { unit -> TranslationUnit? in
            var unit = unit
            unit.text = withoutFillers(unit.text, language: language)
            unit.words = unit.text.split(whereSeparator: \.isWhitespace).count
            return unit.text.isEmpty ? nil : unit
        }
    }

    /// `units` translated on this Mac in one batch, each a segment `by: device`; one whose translation is blank has none.
    /// Their filler words are left out first (`withoutFillers`), so a unit of fillers only is not translated.
    private static func deviceSegments(
        _ units: [TranslationUnit], translator: (any CaptionTranslator)?, from: String, to: String
    ) async throws(APIError) -> [TranslatedSegment] {
        guard let translator else { throw APIError(.notAvailable, "translating captions needs macOS 26") }
        let units = withoutFillers(units, language: from)
        guard !units.isEmpty else { return [] }
        let texts: [String]
        do {
            texts = try await translator.translate(units.map(\.text), from: from, to: to)
        } catch CaptionTranslationError.notInstalled {
            throw notOnThisMac(from: from, to: to)
        } catch let CaptionTranslationError.failed(why) {
            throw APIError(.refused, "translateCaptions: the translation failed: \(why)")
        } catch is CancellationError {
            throw APIError(.refused, "translateCaptions: the translation was cancelled")
        } catch {
            throw APIError(.refused, "translateCaptions: the translation failed: \(error)")
        }
        guard texts.count == units.count else {
            throw APIError(.refused, "translateCaptions: the translation failed: \(texts.count) texts came back for \(units.count)")
        }
        return zip(units, texts).compactMap { unit, text in
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return TranslatedSegment(
                take: unit.take, start: unit.source.lowerBound, end: unit.source.upperBound, text: text, by: .device)
        }
    }

    // MARK: - Together

    private static var tooMany: APIError {
        APIError(
            .outOfRange,
            "translateCaptions: the translation would have more than \(CaptionTranslation.segmentLimit) captions")
    }

    /// `segments` as `DocumentRules` takes them: sorted by their take's place in the transcript and their start (then
    /// their end), never overlapping in a take (one that starts inside the one before it starts at its end; one inside
    /// it is dropped if the Mac translated it, and joined to its text if the script did), their texts trimmed, none
    /// blank, held to `TranslatedSegment.textLimit` characters (a warning says how many were cut).
    static func tidied(_ segments: [TranslatedSegment], in document: EditDocument, warnings: inout [String]) -> [TranslatedSegment] {
        var order: [String: Int] = [:]
        for (index, take) in (document.transcript?.takes ?? []).enumerated() where order[take.take] == nil {
            order[take.take] = index
        }
        let sorted = segments.sorted {
            (order[$0.take] ?? .max, $0.start, $0.end) < (order[$1.take] ?? .max, $1.start, $1.end)
        }
        var tidy: [TranslatedSegment] = []
        for var segment in sorted {
            segment.text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !segment.text.isEmpty, segment.start < segment.end else { continue }
            if let last = tidy.last, last.take == segment.take, segment.start < last.end {
                guard segment.end > last.end else {
                    if segment.by == .script { tidy[tidy.count - 1].text += " " + segment.text }
                    continue
                }
                segment.start = last.end
            }
            tidy.append(segment)
        }
        var cut = 0
        for index in tidy.indices where tidy[index].text.count > TranslatedSegment.textLimit {
            tidy[index].text = String(tidy[index].text.prefix(TranslatedSegment.textLimit))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            cut += 1
        }
        if cut > 0 {
            warnings.append(
                cut == 1
                    ? "1 caption was longer than \(TranslatedSegment.textLimit) characters: it was cut"
                    : "\(cut) captions were longer than \(TranslatedSegment.textLimit) characters: they were cut")
        }
        return tidy
    }
}
