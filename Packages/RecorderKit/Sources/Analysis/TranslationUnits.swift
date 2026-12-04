// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ProjectFormat

/// A sentence of what is said, to translate: a stretch of a take's source (`[start, end)` in `HostTime`, from its first
/// word's start to its last word's end, never empty) and its words as the transcript has them.
public struct TranslationUnit: Equatable, Sendable {
    public var take: String
    public var source: Range<HostTime>
    /// The words, trimmed, joined by a space.
    public var text: String
    /// How many words it has.
    public var words: Int

    public init(take: String, source: Range<HostTime>, text: String, words: Int) {
        self.take = take
        self.source = source
        self.text = text
        self.words = words
    }
}

/// What the Mac translates (subtítulos traducidos design, "Unidades del modo automático"): the sentences of the words that
/// are kept in the sequence, in the order of the output.
public enum TranslationUnits {
    /// The sentences of the words kept in the sequence (`TranscriptTiming.keptWords(of:timeMap:)`, blank words left out),
    /// in output order. A sentence ends after a word that ends one (`.`, `?`, `!` or `…`, as `captionLines-1` reads it),
    /// before a word with `breakBefore`, at a silence of `CaptionLines.gapBreak` (700 ms) or more of the output, and where
    /// the take changes; a sentence over a cut within its take is one, since the cut closes in the output. `[]` without a
    /// transcript.
    public static func sentences(of document: EditDocument, timeMap: TimeMap) -> [TranslationUnit] {
        guard let transcript = document.transcript else { return [] }
        return sentences(of: spokenWords(of: document, timeMap: timeMap)[...], in: transcript)
    }

    // MARK: - Internal

    /// The words kept in the sequence that are not blank, in output order: what is heard.
    static func spokenWords(of document: EditDocument, timeMap: TimeMap) -> [KeptWord] {
        TranscriptTiming.keptWords(of: document, timeMap: timeMap).filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// The sentences of `words`, which follow each other in the output (`spokenWords`, or a run of them), as `sentences`
    /// makes them.
    static func sentences(of words: ArraySlice<KeptWord>, in transcript: Transcript) -> [TranslationUnit] {
        var units: [TranslationUnit] = []
        var current: [KeptWord] = []
        func finish() {
            if let unit = unit(of: current, in: transcript) { units.append(unit) }
            current = []
        }
        for word in words {
            if let previous = current.last {
                let breaks = transcript.takes[word.ref.take].words[word.ref.word].breakBefore
                if breaks || word.ref.take != previous.ref.take || CaptionLines.endsSentence(previous.text)
                    || word.output.lowerBound - previous.output.upperBound >= CaptionLines.gapBreak
                {
                    finish()
                }
            }
            current.append(word)
        }
        finish()
        return units
    }

    /// The unit of `words`, of one take: from the earliest start to the latest end of their sources (a nanosecond long at
    /// least), their texts trimmed and joined by a space. `nil` for none.
    static func unit(of words: [KeptWord], in transcript: Transcript) -> TranslationUnit? {
        guard let first = words.first else { return nil }
        let take = transcript.takes[first.ref.take]
        var (start, end) = (UInt64.max, UInt64.min)
        for word in words {
            let source = take.words[word.ref.word]
            start = min(start, source.start.nanoseconds)
            end = max(end, source.end.nanoseconds)
        }
        if end <= start { end = start == .max ? start : start + 1 }
        let text = words.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
        return TranslationUnit(
            take: take.take, source: HostTime(nanoseconds: start)..<HostTime(nanoseconds: end), text: text, words: words.count)
    }
}
