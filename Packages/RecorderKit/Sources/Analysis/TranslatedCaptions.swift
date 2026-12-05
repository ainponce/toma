// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ProjectFormat

/// The captions of a translation, `translatedCaptions-1` (subtítulos traducidos design, "De segmentos a subtítulos"): with
/// `captions.translation`, `CaptionLines.captions(of:timeMap:outputSize:)` draws them from its segments instead of the
/// transcript's words. A pure function of the document over output time, built once a scene like `captionLines-1`'s.
/// Frozen: a change of rule is a new id.
///
/// - A segment is shown over the output range of its source (`TimeMap.outputRange(ofSource:take:)`, the cuts inside it
///   closed), unless less than half of what is said in it stays in the sequence: fewer than half of the words of its take
///   whose middle is in its range (not blank) are kept (`TranscriptTiming.isCut`, the words' rule), so the silences cut
///   inside it (shortened pauses, a cut around a long wait) never hide it. A segment with no word in it is hidden when less
///   than half of its range stays. One that cannot be placed (its take not in the transcript or not in the sequence, its
///   range empty or inverted, its text blank: a document edited by hand) is left out, never trapped on.
/// - Its text, in capitals in the captions' language when the style asks, is cut into captions of `captionLines-1`'s
///   capacity with balanced lines (`CaptionLines.capacity(outputSize:)`): a caption ends after a sentence end (`.`, `?`, `!`
///   or `…`, or the full-width `。`, `？` or `！`, closing quotes and brackets after it ignored), at a line break of the text
///   and where the next word no longer fits. A run of characters without a space longer than a line, of a script written
///   without spaces (Chinese, Japanese, Thai…), is cut between its characters, none of them put on a line's start that
///   cannot open one (`、`, `。`, a closing bracket); any other word longer than a line stays whole, as `captionLines-1`
///   keeps it.
/// - Each caption takes its share of the segment's time in proportion to its characters (without the spaces put between
///   its words), one after the other, and at least `min(CaptionLines.minimumDuration, time / count)`. That time is the
///   segment's output range and, when it is less than `minimumDuration` for each caption, as much of the silence after it
///   as they need, up to the start of the next segment or the end of the output. The last ends `CaptionLines.tail` after
///   the range. Every caption lasts at least `minimumDuration`, never past the start of the next one nor the end of the
///   output; one left with no time (its segment overlapped by another) is not shown.
/// - Each word of a caption is over its share of the caption by characters, to the start of the next word (the last, to
///   the caption's end), and points to the word of the transcript heard at its start: the last word of the segment's take
///   kept and started by then, or failing it its first, so a double click on the timeline still finds the text. The words
///   are not the ones said: the render draws them without the highlight.
public enum TranslatedCaptions {
    public static let id = "translatedCaptions-1"

    public static func captions(
        of document: EditDocument, translation: CaptionTranslation, timeMap: TimeMap, outputSize: SIMD2<Int>
    ) -> [Caption] {
        guard let transcript = document.transcript, !translation.segments.isEmpty else { return [] }
        let capacity = CaptionLines.capacity(outputSize: outputSize)
        let locale = Locale(identifier: translation.language)
        let uppercase = document.captions.style.uppercase
        var takeIndices: [String: Int] = [:]
        for (index, take) in transcript.takes.enumerated() where takeIndices[take.take] == nil { takeIndices[take.take] = index }
        var clipsByTake: [String: [Clip]] = [:]
        for clip in document.sequence { clipsByTake[clip.take, default: []].append(clip) }
        let kept = TranscriptTiming.keptWords(of: document, timeMap: timeMap)
        let said = Said(transcript, kept: kept)

        var placed: [Placed] = []
        for (order, segment) in translation.segments.enumerated() {
            // Checked before the range is made: an inverted one would trap.
            guard segment.start < segment.end, let take = takeIndices[segment.take], let clips = clipsByTake[segment.take]
            else { continue }
            // Less than half of what is said in it kept hides it; without a word in it, less than half of its range.
            let words = said.words(in: segment.start.nanoseconds..<segment.end.nanoseconds, take: segment.take)
            let span = TranscriptWord(start: segment.start, end: segment.end, text: "")
            let hidden = words.said > 0 ? words.kept * 2 < words.said : TranscriptTiming.isCut(span, take: segment.take, in: clips)
            guard !hidden, let output = timeMap.outputRange(ofSource: segment.start..<segment.end, take: segment.take)
            else { continue }
            let text = uppercase ? segment.text.uppercased(with: locale) : segment.text
            let groups = Self.groups(of: Self.units(of: text, capacity: capacity), capacity: capacity)
            guard groups.map(Self.weight).reduce(0, +) > 0 else { continue }
            placed.append(Placed(output: output, order: order, take: take, groups: groups))
        }
        // In output order, so each knows where the next one starts.
        placed.sort { ($0.output.lowerBound, $0.order) < ($1.output.lowerBound, $1.order) }

        var drafts: [Draft] = []
        for (number, segment) in placed.enumerated() {
            let next = min(number + 1 < placed.count ? placed[number + 1].output.lowerBound : .max, timeMap.duration)
            let starts = Self.starts(of: segment.groups.map(Self.weight), over: segment.output, next: next)
            let last = CaptionLines.added(segment.output.upperBound, CaptionLines.tail)
            for (index, group) in segment.groups.enumerated() {
                let end = index + 1 < starts.count ? starts[index + 1] : last
                drafts.append(
                    Draft(
                        start: starts[index], naturalEnd: end, order: segment.order, index: index, take: segment.take, units: group))
            }
        }
        guard !drafts.isEmpty else { return [] }
        // In output order; segments overlapping (out of the rules) give way to the one that starts later.
        drafts.sort { ($0.start, $0.order, $0.index) < ($1.start, $1.order, $1.index) }

        let heard = Heard(kept, takes: transcript.takes.count)
        var captions: [Caption] = []
        for (index, draft) in drafts.enumerated() {
            let nextStart = index + 1 < drafts.count ? drafts[index + 1].start : Int64.max
            var end = max(draft.naturalEnd, CaptionLines.added(draft.start, CaptionLines.minimumDuration))
            end = min(end, nextStart, timeMap.duration)
            guard end > draft.start else { continue }
            captions.append(Self.caption(of: draft, end: end, capacity: capacity, heard: heard))
        }
        return captions
    }

    // MARK: - Internal

    /// A piece of a segment's text that a line can break before: a word, or a character of a run of a script written
    /// without spaces; `glued`, joined to the one before it without a space; `startsCaption`, after a line break of the
    /// text, so a caption starts with it.
    struct Unit: Equatable {
        var text: String
        var glued: Bool
        var startsCaption = false
    }

    /// The units of `text`: its words (split at any whitespace), each also cut after a full-width sentence end inside it,
    /// and a piece longer than a line of a script written without spaces cut into its characters. The first of a line of
    /// the text after the first starts a caption.
    static func units(of text: String, capacity: (lines: Int, characters: Int)) -> [Unit] {
        var units: [Unit] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let first = units.count
            units += lineUnits(of: line, capacity: capacity)
            if first > 0, first < units.count { units[first].startsCaption = true }
        }
        return units
    }

    /// The units of `line`, a line of a segment's text, as `units(of:capacity:)` makes them.
    private static func lineUnits(of line: Substring, capacity: (lines: Int, characters: Int)) -> [Unit] {
        var units: [Unit] = []
        for token in line.split(whereSeparator: { $0.isWhitespace }) {
            let characters = Array(token)
            var pieces: [ArraySlice<Character>] = []
            var (start, index) = (0, 0)
            while index < characters.count {
                guard fullWidthEnds.contains(characters[index]) else {
                    index += 1
                    continue
                }
                var end = index + 1
                while end < characters.count, closers.contains(characters[end]) || sentenceEnds.contains(characters[end]) { end += 1 }
                if end < characters.count {
                    pieces.append(characters[start..<end])
                    start = end
                }
                index = end
            }
            pieces.append(characters[start...])
            for (number, piece) in pieces.enumerated() {
                let glued = number > 0
                guard piece.count > capacity.characters, piece.contains(where: isWrittenWithoutSpaces) else {
                    units.append(Unit(text: String(piece), glued: glued))
                    continue
                }
                var first = true
                for character in piece {
                    if !first, noLineStart.contains(character) {
                        units[units.count - 1].text.append(character)
                    } else {
                        units.append(Unit(text: String(character), glued: glued || !first))
                    }
                    first = false
                }
            }
        }
        return units
    }

    /// `units` grouped into captions: a new one after a sentence end, after a line break of the text and where the next
    /// unit no longer fits.
    static func groups(of units: [Unit], capacity: (lines: Int, characters: Int)) -> [[Unit]] {
        var groups: [[Unit]] = []
        for unit in units {
            if !unit.startsCaption, var current = groups.last, let last = current.last, !endsSentence(last.text) {
                current.append(unit)
                if split(current, capacity: capacity) != nil {
                    groups[groups.count - 1] = current
                    continue
                }
            }
            groups.append([unit])
        }
        return groups
    }

    /// Where `units` are broken into lines, balanced by characters (`CaptionLines`' rule, with the glued units joined
    /// without a space): the number of units in the first line, all of them when they fit in one; `nil` if they do not fit
    /// the capacity. A lone unit always fits, however long.
    static func split(_ units: [Unit], capacity: (lines: Int, characters: Int)) -> Int? {
        let lengths = units.map(\.text.count)
        let spaces = units.indices.dropFirst().filter { !units[$0].glued }.count
        let total = lengths.reduce(0, +) + spaces
        if units.count == 1 || total <= capacity.characters { return units.count }
        guard capacity.lines >= 2 else { return nil }
        var best: (breakAt: Int, difference: Int, longest: Int)?
        var first = 0
        for breakAt in 1..<units.count {
            first += lengths[breakAt - 1] + (breakAt > 1 && !units[breakAt - 1].glued ? 1 : 0)
            let second = total - first - (units[breakAt].glued ? 0 : 1)
            let difference = abs(first - second)
            // Ties go to the earlier break, the shorter first line.
            if best.map({ difference < $0.difference }) ?? true { best = (breakAt, difference, max(first, second)) }
        }
        guard let best, best.longest <= capacity.characters else { return nil }
        return best.breakAt
    }

    /// Whether the unit ends a sentence: `.`, `?`, `!`, `…`, `。`, `？` or `！`, ignoring closing quotes and brackets after it.
    static func endsSentence(_ text: String) -> Bool {
        var characters = Substring(text)
        while let last = characters.last, closers.contains(last) { characters.removeLast() }
        guard let last = characters.last else { return false }
        return sentenceEnds.contains(last)
    }

    /// Whether `character` is of a script written without spaces between words: Chinese, Japanese, Thai, Lao, Khmer,
    /// Myanmar, Tibetan, and the full-width forms and punctuation of CJK.
    static func isWrittenWithoutSpaces(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x0E00...0x0EFF,  // Thai, Lao
            0x0F00...0x0FFF,  // Tibetan
            0x1000...0x109F,  // Myanmar
            0x1780...0x17FF,  // Khmer
            0x3000...0x30FF,  // CJK symbols and punctuation, Hiragana, Katakana
            0x31F0...0x31FF,  // Katakana phonetic extensions
            0x3400...0x4DBF,  // CJK unified ideographs extension A
            0x4E00...0x9FFF,  // CJK unified ideographs
            0xF900...0xFAFF,  // CJK compatibility ideographs
            0xFF00...0xFFEF,  // Half-width and full-width forms
            0x20000...0x3FFFF:  // CJK unified ideographs extensions B on
            return true
        default:
            return false
        }
    }

    /// What ends a sentence, after a word or inside a run without spaces (`fullWidthEnds`), and what may close it after.
    static let sentenceEnds: Set<Character> = [".", "?", "!", "…", "。", "？", "！"]
    static let fullWidthEnds: Set<Character> = ["。", "？", "！"]
    static let closers: Set<Character> = ["\"", "'", "”", "’", "»", ")", "]", "}", "」", "』", "）", "】", "〉", "》"]

    // MARK: - Private

    /// What a line of a script without spaces never starts with: it stays with the character before it.
    private static let noLineStart: Set<Character> = closers.union(sentenceEnds).union(["、", "，", "：", "；"])

    /// A segment shown: its output range, its place in the translation, the index of its take in the transcript and its
    /// captions' units.
    private struct Placed {
        var output: Range<Int64>
        var order: Int
        var take: Int
        var groups: [[Unit]]
    }

    /// Where the captions of a segment over `output` start, by `weights` (their characters), the next segment (or the end
    /// of the output) at `next`. Their time is the segment's, and when that is less than `CaptionLines.minimumDuration`
    /// each, as much of the silence after it as they need for it, up to `next`. They share that time by their weights,
    /// each starting at least `min(minimumDuration, time / count)` after the one before it and as long before its end.
    static func starts(of weights: [Int], over output: Range<Int64>, next: Int64) -> [Int64] {
        let count = Int64(weights.count)
        let start = output.lowerBound
        let (all, overflow) = CaptionLines.minimumDuration.multipliedReportingOverflow(by: count)
        let end = max(output.upperBound, min(overflow ? .max : CaptionLines.added(start, all), next))
        let length = end - start
        let gap = count > 0 ? min(CaptionLines.minimumDuration, length / count) : 0
        let total = weights.reduce(0, +)
        var starts: [Int64] = []
        var before = 0
        for (index, weight) in weights.enumerated() {
            let proportional = start + share(of: length, part: before, total: max(total, 1))
            let earliest = starts.last.map { $0 + gap } ?? start
            let latest = end - (count - Int64(index)) * gap
            starts.append(min(max(proportional, earliest), latest))
            before += weight
        }
        return starts
    }

    /// A caption before its end is known: where it starts, where its segment would end it, its segment's place in the
    /// translation and its own in the segment (what orders two that start together), the index of its take in the
    /// transcript and its units.
    private struct Draft {
        var start: Int64
        var naturalEnd: Int64
        var order: Int
        var index: Int
        var take: Int
        var units: [Unit]
    }

    /// The words said in each take, by the middle of their source: for a segment, how many of those in its range are kept.
    private struct Said {
        /// By take ID (all the transcript's takes of that ID), the words that are not blank sorted by their middle, and
        /// whether each is kept.
        var byTake: [String: [(middle: UInt64, kept: Bool)]] = [:]

        /// The words of `transcript`, those in `kept` (`TranscriptTiming.keptWords(of:timeMap:)`) kept.
        init(_ transcript: Transcript, kept: [KeptWord]) {
            var isKept = transcript.takes.map { [Bool](repeating: false, count: $0.words.count) }
            // `kept` is of `transcript`'s words: its places are in it.
            for word in kept { isKept[word.ref.take][word.ref.word] = true }
            for (takeIndex, take) in transcript.takes.enumerated() {
                for (wordIndex, word) in take.words.enumerated()
                where !word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let (start, end) = (word.start.nanoseconds, max(word.end.nanoseconds, word.start.nanoseconds))
                    byTake[take.take, default: []].append((start + (end - start) / 2, isKept[takeIndex][wordIndex]))
                }
            }
            for take in byTake.keys { byTake[take]?.sort { $0.middle < $1.middle } }
        }

        /// How many words of `take` have their middle in `range` (nanoseconds of its source), and how many of them are kept.
        func words(in range: Range<UInt64>, take: String) -> (said: Int, kept: Int) {
            guard let words = byTake[take] else { return (0, 0) }
            var (low, high) = (0, words.count)
            while low < high {
                let middle = low + (high - low) / 2
                if words[middle].middle < range.lowerBound { low = middle + 1 } else { high = middle }
            }
            var (said, kept) = (0, 0)
            for word in words[low...] {
                guard word.middle < range.upperBound else { break }
                said += 1
                if word.kept { kept += 1 }
            }
            return (said, kept)
        }
    }

    /// The words of the transcript kept, by the output time they start at: those of each take, and all of them.
    private struct Heard {
        var byTake: [[(start: Int64, ref: TranscriptWordRef)]]
        var all: [(start: Int64, ref: TranscriptWordRef)]

        /// `kept` in output order (`TranscriptTiming.keptWords(of:timeMap:)`).
        init(_ kept: [KeptWord], takes: Int) {
            all = kept.map { ($0.output.lowerBound, $0.ref) }
            byTake = Array(repeating: [], count: takes)
            for word in all where byTake.indices.contains(word.ref.take) { byTake[word.ref.take].append(word) }
        }

        /// The word of take `take` heard at output time `τ`: the last kept one that starts by then, or its first; of any
        /// take when it has none kept. A take without words points to its first place.
        func word(atOutput τ: Int64, take: Int) -> TranscriptWordRef {
            if byTake.indices.contains(take), let ref = Self.word(atOutput: τ, in: byTake[take]) { return ref }
            return Self.word(atOutput: τ, in: all) ?? TranscriptWordRef(take: take, word: 0)
        }

        private static func word(atOutput τ: Int64, in words: [(start: Int64, ref: TranscriptWordRef)]) -> TranscriptWordRef? {
            guard !words.isEmpty else { return nil }
            var (low, high) = (0, words.count)
            while low < high {
                let middle = low + (high - low) / 2
                if words[middle].start <= τ { low = middle + 1 } else { high = middle }
            }
            return words[max(low - 1, 0)].ref
        }
    }

    /// The characters a group of units weighs in its segment's time.
    private static func weight(_ units: [Unit]) -> Int { units.reduce(0) { $0 + $1.text.count } }

    /// `length × part / total`, rounded down, without overflowing: `part` is at most `total`, which is positive.
    private static func share(of length: Int64, part: Int, total: Int) -> Int64 {
        let product = length.multipliedFullWidth(by: Int64(part))
        return Int64(total).dividingFullWidth(product).quotient
    }

    /// The caption of `draft` over `[draft.start, end)`: its lines (`split`), each a list of words (its units, those glued
    /// joined), each word over its share by characters and pointing to the word heard at its start.
    private static func caption(of draft: Draft, end: Int64, capacity: (lines: Int, characters: Int), heard: Heard) -> Caption {
        let units = draft.units
        let breakAt = split(units, capacity: capacity) ?? units.count
        var texts: [[String]] = []
        for range in [0..<breakAt, breakAt..<units.count] where !range.isEmpty {
            var words: [String] = []
            for position in range {
                if position > range.lowerBound, units[position].glued {
                    words[words.count - 1] += units[position].text
                } else {
                    words.append(units[position].text)
                }
            }
            texts.append(words)
        }
        let weights = texts.joined().map(\.count)
        let total = max(weights.reduce(0, +), 1)
        let length = end - draft.start
        var starts: [Int64] = []
        var before = 0
        for weight in weights {
            starts.append(draft.start + share(of: length, part: before, total: total))
            before += weight
        }
        var lines: [[CaptionWord]] = []
        var number = 0
        for line in texts {
            var words: [CaptionWord] = []
            for text in line {
                let start = starts[number]
                let wordEnd = number + 1 < starts.count ? starts[number + 1] : end
                words.append(CaptionWord(ref: heard.word(atOutput: start, take: draft.take), text: text, output: start..<wordEnd))
                number += 1
            }
            lines.append(words)
        }
        let text = lines.map { $0.map(\.text).joined(separator: " ") }.joined(separator: "\n")
        return Caption(output: draft.start..<end, lines: lines, text: text)
    }
}
