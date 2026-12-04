// SPDX-License-Identifier: GPL-3.0-or-later
import ProjectFormat
import Testing

@testable import Analysis

/// A script's paragraphs aligned to what was said, for its captions (subtítulos traducidos design, "Alineación del modo
/// guion").

private typealias F = TranscriptFixtures

/// The three paragraphs of the script, as said.
private let first = ["Hola", "a", "todos.", "Hoy", "vamos", "a", "ver", "el", "panel."]
private let second = ["Primero", "abrimos", "el", "menú", "de", "ventas."]
private let third = ["Al", "final", "guardamos", "los", "cambios."]

private let script = [
    ScriptCaption(said: "Hola a todos. Hoy vamos a ver el panel.", caption: "Hello everyone. Today we'll look at the panel."),
    ScriptCaption(said: "Primero abrimos el menú de ventas.", caption: "First we open the sales menu."),
    ScriptCaption(said: "Al final guardamos los cambios.", caption: "At the end we save the changes."),
]

/// What `words` (said 0.4 s apart, 0.3 s each, over one clip of the take) align `paragraphs` to.
private func aligned(_ paragraphs: [ScriptCaption], heard words: [TranscriptWord]) throws -> ScriptCaptionAlignment {
    let document = F.document(sequence: [F.clip(1, from: 0, to: 3600)], words: words)
    return try ScriptCaptionAlignment.align(paragraphs, document: document, timeMap: TimeMap(sequence: document.sequence))
}

private func segment(_ text: String, _ words: [TranscriptWord], _ range: ClosedRange<Int>, take: String = F.takeID) -> TranslatedSegment {
    TranslatedSegment(take: take, start: words[range.lowerBound].start, end: words[range.upperBound].end, text: text, by: .script)
}

@Suite struct ScriptCaptionAlignmentTests {
    @Test func aScriptSaidAsWrittenIsItsSentences() throws {
        let words = F.words(first + second + third)
        let alignment = try aligned(script, heard: words)
        // The first paragraph has two sentences, as its caption: one segment each.
        #expect(
            alignment.segments == [
                segment("Hello everyone.", words, 0...2), segment("Today we'll look at the panel.", words, 3...8),
                segment("First we open the sales menu.", words, 9...14), segment("At the end we save the changes.", words, 15...19),
            ])
        #expect(alignment.unheard.isEmpty && alignment.leftovers.isEmpty)
        // Its marks are taken out.
        var cued = script
        cued[1].said = "[[menu]] Primero abrimos el menú [[ventas]] de ventas."
        #expect(try aligned(cued, heard: words) == alignment)
    }

    @Test func aSkippedParagraphIsUnheardAndMovesNothing() throws {
        let words = F.words(first + third)
        let alignment = try aligned(script, heard: words)
        #expect(alignment.unheard == [1])
        #expect(
            alignment.segments == [
                segment("Hello everyone.", words, 0...2), segment("Today we'll look at the panel.", words, 3...8),
                segment("At the end we save the changes.", words, 9...13),
            ])
        #expect(alignment.leftovers.isEmpty)
    }

    @Test func anImprovisationIsLeftOverAndAFillerIsNot() throws {
        let adLib = ["fíjense", "bien", "qué", "lindo", "queda"]
        let words = F.words(first + adLib + second + ["eh"] + third)
        let alignment = try aligned(script, heard: words)
        #expect(alignment.leftovers == [TranslationUnit(take: F.takeID, source: words[9].start..<words[13].end, text: "fíjense bien qué lindo queda", words: 5)])
        #expect(
            alignment.segments == [
                segment("Hello everyone.", words, 0...2), segment("Today we'll look at the panel.", words, 3...8),
                segment("First we open the sales menu.", words, 14...19), segment("At the end we save the changes.", words, 21...25),
            ])
        #expect(alignment.unheard.isEmpty)
        // Two words are not enough either; before the first paragraph and after the last, three are.
        let short = try aligned(script, heard: F.words(["bueno", "chicos"] + first + second + third + ["y", "eso", "es", "todo"]))
        #expect(short.leftovers.map(\.text) == ["y eso es todo"])
    }

    @Test func wordsHeardAmissStillMatch() throws {
        // "Ola", "todoz" and "bamos" are 0.75 similar or more; "pan" to "panel" is not.
        let heard = ["Ola", "a", "todoz.", "Hoy", "bamos", "a", "ver", "el", "pan."]
        let words = F.words(heard)
        let alignment = try aligned([script[0]], heard: words)
        #expect(alignment.segments == [segment("Hello everyone.", words, 0...2), segment("Today we'll look at the panel.", words, 3...7)])
        // The paragraph's stretch goes to its last word that matches: what follows is not in it.
        #expect(alignment.leftovers.isEmpty)
    }

    @Test func aParagraphIsFoundFrom40PercentOfItsWords() throws {
        let paragraph = [ScriptCaption(said: "uno dos tres cuatro cinco seis siete ocho nueve diez", caption: "one to ten")]
        let four = F.words(["uno", "dos", "tres", "cuatro"])
        #expect(try aligned(paragraph, heard: four).segments == [segment("one to ten", four, 0...3)])
        let three = F.words(["uno", "dos", "tres"])
        let unheard = try aligned(paragraph, heard: three)
        #expect(unheard.unheard == [0] && unheard.segments.isEmpty)
        // What was said of it is then speech outside the script.
        #expect(unheard.leftovers.map(\.text) == ["uno dos tres"])
        // A paragraph without a word cannot be found.
        #expect(try aligned([ScriptCaption(said: "¿…?", caption: "?")], heard: four).unheard == [0])
    }

    @Test func sentencesGoTheirOwnWayOnlyWhenTheCountsMatch() throws {
        let words = F.words(first)
        // One sentence in the caption for two said: the paragraph is one segment.
        let one = [ScriptCaption(said: script[0].said, caption: "Hello everyone, today we'll look at the panel.")]
        #expect(try aligned(one, heard: words).segments == [segment("Hello everyone, today we'll look at the panel.", words, 0...8)])
        // Three for two: one segment too.
        let three = [ScriptCaption(said: script[0].said, caption: "Hello. Everyone. Today the panel.")]
        #expect(try aligned(three, heard: words).segments == [segment("Hello. Everyone. Today the panel.", words, 0...8)])
        // A line break ends a sentence, in what is said and in the caption.
        let lines = [ScriptCaption(said: "Hola a todos\nHoy vamos a ver el panel", caption: "Hello everyone\nToday we'll look at the panel")]
        #expect(
            try aligned(lines, heard: words).segments == [
                segment("Hello everyone", words, 0...2), segment("Today we'll look at the panel", words, 3...8),
            ])
        // A sentence not heard goes with the next one heard.
        let late = F.words(Array(first[3...]))
        #expect(try aligned([script[0]], heard: late).segments == [segment("Hello everyone. Today we'll look at the panel.", late, 0...5)])
    }

    @Test func aStretchOverTwoTakesIsASegmentInEach() throws {
        let paragraph = [ScriptCaption(said: "Hola a todos hoy vamos a ver el panel", caption: "Hello everyone today we are going to see the panel")]
        let firstWords = F.words(Array(first[0..<5]))
        let secondWords = F.words(Array(first[5...]))
        let document = F.withOtherTake(
            F.document(sequence: [F.clip(1, from: 0, to: 2)], words: firstWords), words: secondWords,
            clips: [F.otherClip(1, from: 0, to: 2)])
        let alignment = try ScriptCaptionAlignment.align(paragraph, document: document, timeMap: TimeMap(sequence: document.sequence))
        // 5 and 4 words heard: 10 × 5 / 9 rounds to 6 words of the caption in the first.
        #expect(
            alignment.segments == [
                segment("Hello everyone today we are going", firstWords, 0...4),
                segment("to see the panel", secondWords, 0...3, take: F.otherTakeID),
            ])
    }

    @Test func anEmptyCaptionIsNoSegmentButItsWordsAreTheScripts() throws {
        var quiet = script
        quiet[1].caption = "  "
        let alignment = try aligned(quiet, heard: F.words(first + second + third))
        #expect(alignment.segments.map(\.text) == ["Hello everyone.", "Today we'll look at the panel.", "At the end we save the changes."])
        #expect(alignment.unheard.isEmpty && alignment.leftovers.isEmpty)
    }

    @Test func tooManyCellsIsTooLong() throws {
        // 6000 words of script against 7000 heard: 42 million cells.
        let long = [ScriptCaption(said: Array(repeating: "palabra", count: 6000).joined(separator: " "), caption: "word")]
        let words = (0..<7000).map { F.word("dicho", at: Double($0) * 0.4) }
        #expect(throws: ScriptAlignmentError.tooLong) { try aligned(long, heard: words) }
        #expect(ScriptCaptionAlignment.cellLimit == 40_000_000)
        // Without words heard there is nothing to align: every paragraph is unheard.
        #expect(try aligned(script, heard: []) == ScriptCaptionAlignment(segments: [], leftovers: [], unheard: [0, 1, 2]))
    }
}
