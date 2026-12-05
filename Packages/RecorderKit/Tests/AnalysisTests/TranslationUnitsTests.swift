// SPDX-License-Identifier: GPL-3.0-or-later
import ProjectFormat
import Testing

@testable import Analysis

/// The sentences of the automatic translation (subtítulos traducidos design, "Unidades del modo automático").

private typealias F = TranscriptFixtures

private func sentences(_ document: EditDocument) -> [TranslationUnit] {
    TranslationUnits.sentences(of: document, timeMap: TimeMap(sequence: document.sequence))
}

@Suite struct TranslationUnitsTests {
    @Test func aSentenceEndsAtItsPunctuationABreakOrASilence() {
        let punctuated = F.document(words: F.words(["Hola", "a", "todos.", "¿Listos?", "«Vamos»", "ya…", "dale"]))
        #expect(sentences(punctuated).map(\.text) == ["Hola a todos.", "¿Listos?", "«Vamos» ya…", "dale"])
        // A break the user asked for.
        let asked = F.document(words: [F.word("uno", at: 0), F.word("dos", at: 0.4), F.word("tres", at: 0.8, breakBefore: true)])
        #expect(sentences(asked).map(\.text) == ["uno dos", "tres"])
        // A silence of 0.7 s ends one; one of 0.69 s does not.
        let gap = F.document(words: [F.word("a", at: 0), F.word("b", at: 1.0), F.word("c", at: 1.99)])
        #expect(sentences(gap).map(\.text) == ["a", "b c"])
    }

    @Test func eachIsItsTakesStretchFromItsFirstWordToItsLast() {
        let words = F.words(["Hola", "a", "todos.", "Hoy", "vemos"])
        let units = sentences(F.document(words: words))
        #expect(
            units == [
                TranslationUnit(take: F.takeID, source: words[0].start..<words[2].end, text: "Hola a todos.", words: 3),
                TranslationUnit(take: F.takeID, source: words[3].start..<words[4].end, text: "Hoy vemos", words: 2),
            ])
        // The text is the words as written, trimmed, joined by a space; a blank word is no word.
        let spaced = F.document(words: [F.word(" hola ", at: 0), F.word("  ", at: 0.4), F.word("mundo\n", at: 0.8)])
        #expect(sentences(spaced).map(\.text) == ["hola mundo"])
        #expect(sentences(spaced).map(\.words) == [2])
        // A word of no length still gives a stretch of some.
        let instant = sentences(F.document(words: [F.word("ya", at: 1, length: 0)]))
        #expect(instant.map(\.source) == [F.source(1)..<HostTime(nanoseconds: F.source(1).nanoseconds + 1)])
    }

    @Test func aTakeChangeEndsASentence() {
        // The first take's clip ends just as "dos" does, so the second's words follow without a silence.
        let document = F.withOtherTake(
            F.document(sequence: [F.clip(1, from: 0, to: 0.7)], words: F.words(["uno", "dos"])), words: F.words(["tres", "cuatro"]),
            clips: [F.otherClip(1, from: 0, to: 2)])
        let units = sentences(document)
        #expect(units.map(\.text) == ["uno dos", "tres cuatro"])
        #expect(units.map(\.take) == [F.takeID, F.otherTakeID])
        #expect(units[1].source == F.source(0)..<F.source(0.7))
        // In the order of the output: the second take played first.
        var swapped = document
        swapped.sequence = [document.sequence[1], document.sequence[0]]
        #expect(sentences(swapped).map(\.text) == ["tres cuatro", "uno dos"])
    }

    @Test func aSentenceEndsWhereItsTakesSourceGoesBack() {
        // A take's clips played out of their order (a document edited by hand): "tres cuatro" then "uno dos", one after
        // the other in the output. Like a change of take, the source going back ends a sentence, so no stretch of the
        // source runs over the other's.
        let words = F.words(["uno", "dos", "tres", "cuatro"])
        let transcript = F.document(words: words).transcript!
        let order = [2, 3, 0, 1]
        let heard = order.enumerated().map { index, word in
            KeptWord(
                ref: TranscriptWordRef(take: 0, word: word), text: words[word].text,
                output: Int64(index) * 400_000_000..<Int64(index) * 400_000_000 + 300_000_000)
        }
        #expect(
            TranslationUnits.sentences(of: heard[...], in: transcript) == [
                TranslationUnit(take: F.takeID, source: words[2].start..<words[3].end, text: "tres cuatro", words: 2),
                TranslationUnit(take: F.takeID, source: words[0].start..<words[1].end, text: "uno dos", words: 2),
            ])
    }

    @Test func cutWordsAreLeftOutAndACutInsideASentenceIsClosed() {
        // "dos" is cut; "uno" and "tres" are 0.1 s apart in the output: one sentence, over the cut.
        let words = F.words(["uno", "dos", "tres"])
        let document = F.document(sequence: [F.clip(1, from: 0, to: 0.35), F.clip(2, from: 0.75, to: 30)], words: words)
        #expect(sentences(document) == [TranslationUnit(take: F.takeID, source: words[0].start..<words[2].end, text: "uno tres", words: 2)])
        // All cut, or no transcript: none.
        #expect(sentences(F.document(sequence: [F.clip(1, from: 20, to: 30)], words: words)).isEmpty)
        var bare = F.document(words: words)
        bare.transcript = nil
        #expect(sentences(bare).isEmpty)
    }
}
