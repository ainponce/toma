// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ProjectFormat

/// A paragraph of a script and its translation: what is said, and the caption shown while it is (empty: none, on purpose).
public struct ScriptCaption: Equatable, Sendable {
    public var said: String
    public var caption: String

    public init(said: String, caption: String) {
        self.said = said
        self.caption = caption
    }
}

public enum ScriptAlignmentError: Error, Equatable {
    /// The script's words times the words heard are more than `ScriptCaptionAlignment.cellLimit`.
    case tooLong
}

/// A script's paragraphs found in what is said, for its captions (subtítulos traducidos design, "Alineación del modo
/// guion"), `scriptCaptionAlign-1`. Frozen: a change of rule is a new id.
///
/// - The words of each paragraph's `said`, without its cue marks (`ScriptCues.lenient`), normalized as `ScriptWords`,
///   are aligned as one script with the words heard (`TranscriptTiming.keptWords`, not blank, normalized the same way) by
///   a longest common subsequence, global and monotonic, in which two words match when `TeleprompterAlignment.similarity`
///   is at least its `minimumSimilarity` (0.75): a paragraph skipped or something improvised moves nothing else. More
///   than `cellLimit` pairs of words is `ScriptAlignmentError.tooLong`.
/// - A paragraph's matches after its first are moved to the earliest words heard that match them, in order (`compact`),
///   and a group of one or two of them apart from the rest by more than four words heard without a match, at either of its
///   ends, is dropped (`trimEdges`): its last words said again in what is improvised after it are not its end.
/// - A paragraph is found when 40 % of its words or more match, and two at least when it has two or more (one common short
///   word never finds it); its stretch is the words heard from its first match to its last. One not found is in
///   `unheard`, and gives no segment.
/// - When `said` and `caption` have as many sentences (more than one), each sentence of the caption is over the stretch of
///   its own (a sentence with no match goes with the one before it heard, or the first one after); otherwise the paragraph
///   is one segment. A sentence ends where `ScriptWords` ends one (a line break, or `.`, `?`, `!` or `…` and a space), and
///   in a caption also after `。`, `？` or `！`. A blank caption gives no segment, on purpose.
/// - A stretch over more than one take is a segment in each (a new one also where a take's source goes back, its clips
///   played out of their order), their text shared by the words heard in each, cut between words (between characters,
///   for a script written without spaces with fewer words than parts).
/// - What is heard outside every paragraph found is grouped into sentences as `TranslationUnits` groups it. Those next to
///   a paragraph found (from the end of its stretch, or to the start of the next one's) that say its first or last words
///   again, 60 % of their words or more (`isRepetition`: a false start, a sentence read twice), are its own: its segments
///   stretch over them, within the take its stretch ends (or starts) in. Of the others, those of `leftoverWords` words or
///   more are the `leftovers`, for the Mac to translate; shorter ones, fillers mostly, are dropped.
public struct ScriptCaptionAlignment: Equatable, Sendable {
    public static let id = "scriptCaptionAlign-1"

    /// By `.script`, sorted by their take's place in the transcript and then their start, never overlapping in a take.
    public var segments: [TranslatedSegment]
    /// Kept speech outside every paragraph found, in output order: sentences of `leftoverWords` words or more.
    public var leftovers: [TranslationUnit]
    /// The indices in the script of the paragraphs not found, in order.
    public var unheard: [Int]

    /// The most pairs of a script's word and a word heard that are aligned (each a cell of the alignment's table).
    public static let cellLimit = 40_000_000
    /// The fewest words of a sentence said outside the script that is translated.
    public static let leftoverWords = 3
    /// The most words heard without a match between two matches of a paragraph that keep them in one group (`trimEdges`).
    static let edgeGap = 4
    /// The most matches of a group at a paragraph's edge that is dropped when it is apart from the rest (`trimEdges`).
    static let edgeMatches = 2
    /// The share of a sentence's words, in percent, that says a paragraph's words again (`isRepetition`).
    static let repetitionShare = 60

    public init(segments: [TranslatedSegment], leftovers: [TranslationUnit], unheard: [Int]) {
        self.segments = segments
        self.leftovers = leftovers
        self.unheard = unheard
    }

    public static func align(
        _ script: [ScriptCaption], document: EditDocument, timeMap: TimeMap
    ) throws(ScriptAlignmentError) -> ScriptCaptionAlignment {
        let heard = TranslationUnits.spokenWords(of: document, timeMap: timeMap)
        var scriptWords: [String] = []
        var paragraphs: [Paragraph] = []
        for item in script {
            let words = ScriptWords(ScriptCues.lenient(item.said).display)
            let first = scriptWords.count
            scriptWords += words.words.map(\.text)
            let starts = words.words.indices.filter { words.sentenceStart(of: $0) == $0 }.map { first + $0 }
            paragraphs.append(Paragraph(words: first..<scriptWords.count, sentenceStarts: starts))
        }
        let (cells, overflow) = scriptWords.count.multipliedReportingOverflow(by: heard.count)
        guard !overflow, cells <= cellLimit else { throw .tooLong }
        guard let transcript = document.transcript else {
            return ScriptCaptionAlignment(segments: [], leftovers: [], unheard: Array(script.indices))
        }
        let heardWords = heard.map { ScriptWords.normalized($0.text) }
        var matched = matches(scriptWords, heardWords)

        // Each paragraph's stretch, from its first match to its last, once its matches are compact and its stray edges gone.
        var spans = [ClosedRange<Int>?](repeating: nil, count: paragraphs.count)
        var unheard: [Int] = []
        var covered = [Bool](repeating: false, count: heard.count)
        for (number, paragraph) in paragraphs.enumerated() {
            compact(&matched, of: paragraph.words, script: scriptWords, heard: heardWords)
            trimEdges(&matched, of: paragraph.words)
            let found = paragraph.words.compactMap { matched[$0] }
            guard isFound(found.count, of: paragraph.words.count), let first = found.first, let last = found.last else {
                unheard.append(number)
                continue
            }
            spans[number] = first...last
            for index in first...last { covered[index] = true }
        }

        // What is heard outside every stretch, by runs between two of them, in sentences: those that say a paragraph's
        // first or last words again (a false start, a sentence read twice) are its own; the others of `leftoverWords`
        // words or more are left over.
        var endingAt: [Int: Int] = [:]
        var startingAt: [Int: Int] = [:]
        for (number, span) in spans.enumerated() {
            guard let span else { continue }
            endingAt[span.upperBound] = number
            startingAt[span.lowerBound] = number
        }
        var stretchedStart = [Int?](repeating: nil, count: paragraphs.count)
        var stretchedEnd = [Int?](repeating: nil, count: paragraphs.count)
        var leftovers: [TranslationUnit] = []
        var start = 0
        while start < heard.count {
            guard !covered[start] else {
                start += 1
                continue
            }
            var end = start
            while end < heard.count, !covered[end] { end += 1 }
            let sentences = TranslationUnits.sentenceRanges(of: heard[start..<end], in: transcript)
            func repeats(_ sentence: Range<Int>, _ number: Int?) -> Bool {
                guard let number else { return false }
                return isRepetition(heardWords[sentence], of: scriptWords[paragraphs[number].words])
            }
            // From the run's start, what the paragraph before it says again; from its end, what the one after it does. A
            // paragraph's segments stretch over them while they are of the take its stretch ends (or starts) in.
            var (low, high) = (0, sentences.count)
            if let before = start > 0 ? endingAt[start - 1] : nil {
                var stretching = true
                while low < high, repeats(sentences[low], before) {
                    stretching = stretching && heard[sentences[low].lowerBound].ref.take == heard[start - 1].ref.take
                    if stretching { stretchedEnd[before] = sentences[low].upperBound - 1 }
                    low += 1
                }
            }
            if let after = end < heard.count ? startingAt[end] : nil {
                var stretching = true
                while high > low, repeats(sentences[high - 1], after) {
                    stretching = stretching && heard[sentences[high - 1].lowerBound].ref.take == heard[end].ref.take
                    if stretching { stretchedStart[after] = sentences[high - 1].lowerBound }
                    high -= 1
                }
            }
            for sentence in sentences[low..<high] where sentence.count >= leftoverWords {
                if let unit = TranslationUnits.unit(of: Array(heard[sentence]), in: transcript) { leftovers.append(unit) }
            }
            start = end
        }

        var segments: [TranslatedSegment] = []
        for (number, paragraph) in paragraphs.enumerated() {
            guard let span = spans[number] else { continue }
            let caption = script[number].caption
            let sentences = captionSentences(caption)
            guard let opening = sentences.first, let closing = sentences.last else { continue }
            var parts: [(heard: ClosedRange<Int>, text: Range<String.Index>)] = []
            if sentences.count > 1, sentences.count == paragraph.sentenceStarts.count {
                var waiting: String.Index?
                for (index, start) in paragraph.sentenceStarts.enumerated() {
                    let end = index + 1 < paragraph.sentenceStarts.count ? paragraph.sentenceStarts[index + 1] : paragraph.words.upperBound
                    let heardOfIt = (start..<end).compactMap { matched[$0] }
                    let text = sentences[index]
                    if let a = heardOfIt.first, let b = heardOfIt.last {
                        parts.append((a...b, (waiting ?? text.lowerBound)..<text.upperBound))
                        waiting = nil
                    } else if let before = parts.last {
                        parts[parts.count - 1].text = before.text.lowerBound..<text.upperBound
                    } else {
                        waiting = waiting ?? text.lowerBound
                    }
                }
            } else {
                parts = [(span, opening.lowerBound..<closing.upperBound)]
            }
            guard !parts.isEmpty else { continue }
            if let first = stretchedStart[number] { parts[0].heard = first...parts[0].heard.upperBound }
            if let last = stretchedEnd[number] { parts[parts.count - 1].heard = parts[parts.count - 1].heard.lowerBound...last }
            for part in parts {
                segments += Self.segments(of: part.heard, text: String(caption[part.text]), heard: heard, transcript: transcript)
            }
        }
        return ScriptCaptionAlignment(segments: tidied(segments, in: transcript), leftovers: leftovers, unheard: unheard)
    }

    // MARK: - Internal

    /// For each word of `script`, the index of the word of `heard` it is aligned to, if any: a longest common subsequence
    /// of the two by dynamic programming, where two words match when `TeleprompterAlignment.similarity` is at least its
    /// `minimumSimilarity` (an empty word heard matches none). Read back from the end, a match is taken where there is one.
    /// Time `script.count × heard.count`; memory 2 bits a pair.
    static func matches(_ script: [String], _ heard: [String]) -> [Int?] {
        let (n, m) = (script.count, heard.count)
        var result = [Int?](repeating: nil, count: n)
        guard n > 0, m > 0 else { return result }
        // Each distinct word once, and for each of the script's the distinct words heard that match it.
        func ids(_ words: [String]) -> (ids: [Int], distinct: [String]) {
            var table: [String: Int] = [:]
            var distinct: [String] = []
            let ids = words.map { word in
                if let id = table[word] { return id }
                table[word] = distinct.count
                distinct.append(word)
                return distinct.count - 1
            }
            return (ids, distinct)
        }
        let (scriptIDs, scriptDistinct) = ids(script)
        let (heardIDs, heardDistinct) = ids(heard)
        let alike = scriptDistinct.map { word in heardDistinct.indices.filter { Self.alike(word, heardDistinct[$0]) } }

        var previous = [Int32](repeating: 0, count: m + 1)
        var current = previous
        var steps = [UInt8](repeating: 0, count: (n * m + 3) / 4)
        var isAlike = [Bool](repeating: false, count: heardDistinct.count)
        for i in 1...n {
            let similar = alike[scriptIDs[i - 1]]
            for id in similar { isAlike[id] = true }
            let row = (i - 1) * m
            for j in 1...m {
                let step: UInt8
                if isAlike[heardIDs[j - 1]] {
                    current[j] = previous[j - 1] + 1
                    step = Step.both
                } else if previous[j] >= current[j - 1] {
                    current[j] = previous[j]
                    step = Step.script
                } else {
                    current[j] = current[j - 1]
                    step = Step.heard
                }
                let cell = row + j - 1
                steps[cell >> 2] |= step << UInt8((cell & 3) << 1)
            }
            for id in similar { isAlike[id] = false }
            swap(&previous, &current)
        }
        var (i, j) = (n, m)
        while i > 0, j > 0 {
            let cell = (i - 1) * m + j - 1
            switch (steps[cell >> 2] >> UInt8((cell & 3) << 1)) & 3 {
            case Step.both:
                result[i - 1] = j - 1
                (i, j) = (i - 1, j - 1)
            case Step.script:
                i -= 1
            default:
                j -= 1
            }
        }
        return result
    }

    /// Whether a paragraph of `count` words, `found` of them matched, is found: 40 % of its words or more (in whole
    /// numbers), and two of them at least when it has two or more, so one common short word ("y") never finds a short one.
    static func isFound(_ found: Int, of count: Int) -> Bool {
        count > 0 && found * 5 >= count * 2 && (found >= 2 || count == 1)
    }

    /// The matches of `paragraph`'s words (indices in `script`) after its first moved to the earliest words heard that
    /// match them, in order: never later than where the alignment put them, so nothing else moves. The alignment, read back
    /// from the end, takes the latest of two places a word could be matched in; a paragraph's stretch then ran on over
    /// its last words said again in what is improvised after it ("…los pedidos. Fíjense que los pedidos de hoy…"). Its
    /// first match stays: a false start before it is a repetition (`isRepetition`), not its start.
    static func compact(_ matched: inout [Int?], of paragraph: Range<Int>, script: [String], heard: [String]) {
        var previous: Int?
        for index in paragraph {
            guard let current = matched[index] else { continue }
            guard let after = previous else {
                previous = current
                continue
            }
            var earliest = after + 1
            while earliest < current, !alike(script[index], heard[earliest]) { earliest += 1 }
            matched[index] = earliest
            previous = earliest
        }
    }

    /// The matches of `paragraph`'s words without its stray edges: its matches are cut into groups where more than
    /// `edgeGap` words heard without a match are between two of them, and a group at either end of `edgeMatches` matches or
    /// fewer is dropped while another is left. A word or two of the paragraph said inside what is improvised next to it is
    /// not its start or its end, and what is improvised is then left over whole.
    static func trimEdges(_ matched: inout [Int?], of paragraph: Range<Int>) {
        var groups: [[Int]] = []
        for index in paragraph {
            guard let heard = matched[index] else { continue }
            if let last = groups.last?.last, let previous = matched[last], heard - previous - 1 <= edgeGap {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
            }
        }
        var (low, high) = (0, groups.count)
        while high - low > 1, groups[low].count <= edgeMatches {
            for index in groups[low] { matched[index] = nil }
            low += 1
        }
        while high - low > 1, groups[high - 1].count <= edgeMatches {
            for index in groups[high - 1] { matched[index] = nil }
            high -= 1
        }
    }

    /// Whether `sentence`, words heard (normalized), says a paragraph's words again: `repetitionShare` of them or more
    /// match, in order (a longest common subsequence, `alike`), its first words or its last, as many as the sentence has.
    static func isRepetition(_ sentence: ArraySlice<String>, of paragraph: ArraySlice<String>) -> Bool {
        let count = sentence.count
        // `count × repetitionShare` matches cannot come from fewer words of the paragraph.
        guard count > 0, count * repetitionShare <= paragraph.count * 100 else { return false }
        let edge = min(count, paragraph.count)
        for words in [paragraph.prefix(edge), paragraph.suffix(edge)] {
            var row = [Int](repeating: 0, count: words.count + 1)
            for said in sentence {
                var diagonal = 0
                for (column, word) in words.enumerated() {
                    let above = row[column + 1]
                    row[column + 1] = alike(word, said) ? diagonal + 1 : max(above, row[column])
                    diagonal = above
                }
            }
            if row[words.count] * 100 >= count * repetitionShare { return true }
        }
        return false
    }

    /// Whether two normalized words match: `TeleprompterAlignment.similarity(a, b) >= minimumSimilarity`, without working
    /// it out when the lengths alone rule it out (the distance is at least their difference).
    static func alike(_ a: String, _ b: String) -> Bool {
        let (x, y) = (a.unicodeScalars.count, b.unicodeScalars.count)
        guard x > 0, y > 0 else { return x == y }
        if a.unicodeScalars.elementsEqual(b.unicodeScalars) { return true }
        guard 4 * abs(x - y) <= max(x, y) else { return false }
        return TeleprompterAlignment.similarity(a, b) >= TeleprompterAlignment.minimumSimilarity
    }

    /// The sentences of a caption, as ranges of it without the whitespace around them. A sentence ends between two words
    /// (runs of letters and digits) where what is between them holds a line break (cut there), or `.`, `?`, `!` or `…` and
    /// a space (cut at the first space), as `ScriptWords` reads a script, or `。`, `？` or `！` (cut after it and what closes
    /// it). None for a blank caption.
    static func captionSentences(_ caption: String) -> [Range<String.Index>] {
        var cuts: [String.Index] = []
        var (seenWord, gapStart): (Bool, String.Index?) = (false, nil)
        var index = caption.startIndex
        while index < caption.endIndex {
            let character = caption[index]
            if character.isLetter || character.isNumber {
                if let start = gapStart, let cut = cut(in: caption[start..<index]) { cuts.append(cut) }
                (seenWord, gapStart) = (true, nil)
            } else if seenWord, gapStart == nil {
                gapStart = index
            }
            index = caption.index(after: index)
        }
        var sentences: [Range<String.Index>] = []
        var start = caption.startIndex
        for cut in cuts + [caption.endIndex] {
            var (lower, upper) = (start, cut)
            while lower < upper, caption[lower].isWhitespace { lower = caption.index(after: lower) }
            while upper > lower, caption[caption.index(before: upper)].isWhitespace { upper = caption.index(before: upper) }
            if lower < upper { sentences.append(lower..<upper) }
            start = cut
        }
        return sentences
    }

    /// `text` shared among parts by `weights` (the words heard in each), in order: by its words, each part as many as its
    /// share rounded (half up); by its characters when it has fewer words than parts and is of a script written without
    /// spaces. Inside a part, a line break of the text stays (it starts a caption, `translatedCaptions-1`). One part has
    /// the text as it is. A part may be empty.
    static func shared(_ text: String, by weights: [Int]) -> [String] {
        guard weights.count > 1 else { return [text] }
        let lines = text.split(whereSeparator: \.isNewline)
        // The pieces of the text, each with whether a line of it starts with it (but the first).
        func pieces(_ split: (Substring) -> [String]) -> [(text: String, opensLine: Bool)] {
            var pieces: [(text: String, opensLine: Bool)] = []
            for line in lines {
                for (index, piece) in split(line).enumerated() { pieces.append((piece, index == 0 && !pieces.isEmpty)) }
            }
            return pieces
        }
        var all = pieces { $0.split(whereSeparator: { $0.isWhitespace }).map(String.init) }
        var separator = " "
        if all.count < weights.count, text.contains(where: TranslatedCaptions.isWrittenWithoutSpaces) {
            all = pieces { $0.filter { !$0.isWhitespace }.map(String.init) }
            separator = ""
        }
        let total = max(weights.reduce(0, +), 1)
        var parts: [String] = []
        var (start, cumulative) = (0, 0)
        for (index, weight) in weights.enumerated() {
            cumulative += weight
            let end = index == weights.count - 1 ? all.count : max(start, (all.count * cumulative * 2 + total) / (2 * total))
            var part = ""
            for position in start..<end {
                if position > start { part += all[position].opensLine ? "\n" : separator }
                part += all[position].text
            }
            parts.append(part)
            start = end
        }
        return parts
    }

    // MARK: - Private

    /// A paragraph's words in the whole script's, and the first word of each of its sentences.
    private struct Paragraph {
        var words: Range<Int>
        var sentenceStarts: [Int]
    }

    /// A step of the alignment's table: both words matched, a word of the script left out, or a word heard left out.
    private enum Step {
        static let both: UInt8 = 0, script: UInt8 = 1, heard: UInt8 = 2
    }

    /// Where a sentence ends in `gap`, the characters between two words; `nil` if it does not.
    private static func cut(in gap: Substring) -> String.Index? {
        if let newline = gap.firstIndex(where: { $0.isNewline }) { return newline }
        if let end = gap.lastIndex(where: { TranslatedCaptions.fullWidthEnds.contains($0) }) {
            var cut = gap.index(after: end)
            while cut < gap.endIndex, TranslatedCaptions.closers.contains(gap[cut]) { cut = gap.index(after: cut) }
            return cut
        }
        guard gap.contains(where: { $0 == "." || $0 == "?" || $0 == "!" || $0 == "…" }) else { return nil }
        return gap.firstIndex(where: { $0.isWhitespace })
    }

    /// The segments of the words heard in `range`, with `text`: one for each run of them in one take (a new one where the
    /// take changes or its source goes back, `TranslationUnits.follows`), from its first word's start to its last's end,
    /// the text shared by their words (`shared`); none for a part left without text.
    private static func segments(
        of range: ClosedRange<Int>, text: String, heard: [KeptWord], transcript: Transcript
    ) -> [TranslatedSegment] {
        var runs: [[KeptWord]] = []
        for index in range {
            let word = heard[index]
            if let last = runs.last?.last, TranslationUnits.follows(word, last, in: transcript) {
                runs[runs.count - 1].append(word)
            } else {
                runs.append([word])
            }
        }
        var segments: [TranslatedSegment] = []
        for (run, text) in zip(runs, shared(text, by: runs.map(\.count))) where !text.isEmpty {
            guard let unit = TranslationUnits.unit(of: run, in: transcript) else { continue }
            segments.append(
                TranslatedSegment(take: unit.take, start: unit.source.lowerBound, end: unit.source.upperBound, text: text, by: .script))
        }
        return segments
    }

    /// `segments` sorted by their take's place in the transcript and their start, so that none overlaps the one before it
    /// in its take: one that starts inside it starts at its end, and one inside it is joined to its text.
    private static func tidied(_ segments: [TranslatedSegment], in transcript: Transcript) -> [TranslatedSegment] {
        var order: [String: Int] = [:]
        for (index, take) in transcript.takes.enumerated() where order[take.take] == nil { order[take.take] = index }
        let sorted = segments.sorted {
            (order[$0.take] ?? .max, $0.start, $0.end) < (order[$1.take] ?? .max, $1.start, $1.end)
        }
        var tidy: [TranslatedSegment] = []
        for var segment in sorted {
            if let last = tidy.last, last.take == segment.take, segment.start < last.end {
                guard segment.end > last.end else {
                    tidy[tidy.count - 1].text += " " + segment.text
                    continue
                }
                segment.start = last.end
            }
            tidy.append(segment)
        }
        return tidy
    }
}
