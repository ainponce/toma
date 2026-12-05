// SPDX-License-Identifier: GPL-3.0-or-later
import ProjectFormat
import RecorderKitTestSupport
import Testing

@testable import Analysis

/// `translatedCaptions-1` (subtítulos traducidos design, "De segmentos a subtítulos"): the captions of a document with
/// `captions.translation`, from its segments instead of the transcript's words.

private typealias F = TranscriptFixtures
private func ns(_ seconds: Double) -> Int64 { TimeMap.outputNanoseconds(seconds: seconds) }

/// Spanish words of 0.3 s every 0.4 s over the first 10 s of the take.
private let spanish = F.words((0..<25).map { "palabra\($0)" })

private func translated(
    _ segments: [TranslatedSegment], language: String = "en", sequence: [Clip]? = nil, style: CaptionStyle = .default
) -> EditDocument {
    F.translated(F.document(sequence: sequence, words: spanish, style: style), language: language, segments)
}

/// The characters a caption weighs in its segment's time: its text without the spaces put between its words.
private func weight(_ caption: Caption) -> Int { caption.text.filter { !$0.isWhitespace }.count }

@Suite struct TranslatedCaptionsTests {
    @Test func aLongSegmentIsSeveralCaptionsOverItsStretch() {
        let text =
            "This is the sales panel where you can see every order of the month and the customers who bought the most in each region"
        let captions = F.captions(translated([F.segment(text, from: 1, to: 9)]))
        #expect(captions.count == 2)
        // Every word, in order, in captions of at most two balanced lines of 42 characters.
        #expect(captions.flatMap { $0.lines.flatMap { $0.map(\.text) } } == text.split(separator: " ").map(String.init))
        for caption in captions {
            let lines = caption.lines.map { $0.map(\.text).joined(separator: " ") }
            #expect(lines.count <= 2 && lines.allSatisfy { $0.count <= 42 }, "\(lines)")
        }
        #expect(captions[0].lines.count == 2)
        // From the segment's start, one after the other, each over its share of the characters; the last 0.3 s after
        // the segment's end.
        let total = captions.map(weight).reduce(0, +)
        var before = 0
        for (index, caption) in captions.enumerated() {
            #expect(caption.output.lowerBound == ns(1) + ns(8) * Int64(before) / Int64(total))
            before += weight(caption)
            #expect(caption.output.upperBound == (index + 1 < captions.count ? captions[index + 1].output.lowerBound : ns(9.3)))
        }
    }

    @Test func aSentenceEndStartsACaption() {
        let captions = F.captions(translated([F.segment("Hello there. This is Toma!", from: 0, to: 2)]))
        #expect(captions.map(\.text) == ["Hello there.", "This is Toma!"])
        // 11 and 11 characters: half of the 2 s each.
        #expect(captions.map(\.output) == [0..<ns(1), ns(1)..<ns(2.3)])
        // Closing quotes after the end, and the ellipsis, count too.
        let quoted = F.captions(translated([F.segment("He said “stop.” Then… nothing", from: 0, to: 3)]))
        #expect(quoted.map(\.text) == ["He said “stop.”", "Then…", "nothing"])
    }

    @Test func aVerticalOutputHasOneLineOf24() {
        let text = "one two three four five six seven eight nine ten eleven twelve"
        let captions = F.captions(translated([F.segment(text, from: 0, to: 6)]), size: SIMD2(1080, 1920))
        #expect(captions.count > 1)
        #expect(captions.allSatisfy { $0.lines.count == 1 && $0.text.count <= 24 })
        #expect(captions.flatMap { $0.lines.flatMap { $0.map(\.text) } }.joined(separator: " ") == text)
    }

    @Test func aTextWithoutSpacesIsCutByCharacters() {
        // 100 characters of Japanese, no space: 84 (two lines of 42) and 16, never a space put in.
        let japanese = String(repeating: "これは販売パネルです", count: 10)
        let captions = F.captions(translated([F.segment(japanese, from: 0, to: 8)], language: "ja"))
        #expect(captions.count == 2)
        #expect(captions[0].lines.map { $0.map(\.text) }.map { $0.count } == [1, 1])
        #expect(captions[0].lines.allSatisfy { $0[0].text.count == 42 })
        #expect(captions[1].lines.count == 1 && captions[1].text.count == 16)
        #expect(captions.map { $0.text.replacingOccurrences(of: "\n", with: "") }.joined() == japanese)
        #expect(!captions.contains { $0.text.contains(" ") })
        // Its sentence ends start a caption too.
        let sentences = F.captions(translated([F.segment("これは販売パネルです。次に設定を見ます。", from: 0, to: 4)], language: "ja"))
        #expect(sentences.map(\.text) == ["これは販売パネルです。", "次に設定を見ます。"])
        // In a vertical output, 24 a caption.
        let thirty = String(japanese.prefix(30))
        let vertical = F.captions(translated([F.segment(thirty, from: 0, to: 4)], language: "ja"), size: SIMD2(1080, 1920))
        #expect(vertical.map(\.text) == [String(thirty.prefix(24)), String(thirty.suffix(6))])
        // A long word of a language written with spaces stays whole, as `captionLines-1` keeps it.
        let german = "Donaudampfschifffahrtsgesellschaftskapitän"
        let whole = F.captions(translated([F.segment("Der \(german) kommt", from: 0, to: 4)], language: "de"), size: SIMD2(1080, 1920))
        #expect(whole.map(\.text) == ["Der", german, "kommt"])
    }

    @Test func theMinimumNeverRunsOverTheNextCaption() {
        let captions = F.captions(translated([F.segment("Hi.", from: 1, to: 1.2), F.segment("Bye.", from: 1.5, to: 2)]))
        // "Hi." would last 0.8 s, but "Bye." starts 0.5 s after it.
        #expect(captions.map(\.output) == [ns(1)..<ns(1.5), ns(1.5)..<ns(2.3)])
        // Alone, it lasts 0.8 s.
        #expect(F.captions(translated([F.segment("Hi.", from: 1, to: 1.2)])).map(\.output) == [ns(1)..<ns(1.8)])
        // Never past the end of the output.
        let end = F.captions(translated([F.segment("Bye.", from: 1.8, to: 2)], sequence: [F.clip(1, from: 0, to: 2)]))
        #expect(end.map(\.output) == [ns(1.8)..<ns(2)])
    }

    @Test func theCaptionsOfAShortSegmentTakeTheSilenceAfterIt() {
        // Four captions for 0.4 s said: they go on into the silence up to the next segment, 0.8 s each.
        let text = "Yes. Indeed. Absolutely. Right."
        let roomy = F.captions(translated([F.segment(text, from: 1, to: 1.4), F.segment("Next.", from: 6, to: 7)]))
        #expect(roomy.map(\.text) == ["Yes.", "Indeed.", "Absolutely.", "Right.", "Next."])
        #expect(roomy.prefix(4).map(\.output) == [ns(1)..<ns(1.8), ns(1.8)..<ns(2.6), ns(2.6)..<ns(3.4), ns(3.4)..<ns(4.2)])
        // The next one close: what there is up to it, evenly at least (0.6 s for four, 0.15 s each), never 57 ms.
        let tight = F.captions(translated([F.segment(text, from: 1, to: 1.4), F.segment("Next.", from: 1.6, to: 2)]))
        #expect(tight.prefix(4).map(\.output) == [ns(1)..<ns(1.15), ns(1.15)..<ns(1.3), ns(1.3)..<ns(1.45), ns(1.45)..<ns(1.6)])
        // Never past the end of the output.
        let last = F.captions(translated([F.segment(text, from: 1, to: 1.4)], sequence: [F.clip(1, from: 0, to: 2)]))
        #expect(last.map(\.output) == [ns(1)..<ns(1.25), ns(1.25)..<ns(1.5), ns(1.5)..<ns(1.75), ns(1.75)..<ns(2)])
        // With time enough, by characters, but none shorter than 0.8 s: "Then…" gets 0.8 s, not 0.6.
        let quoted = F.captions(translated([F.segment("He said “stop.” Then… nothing", from: 0, to: 3)]))
        #expect(quoted.map(\.output) == [0..<ns(1.4), ns(1.4)..<ns(2.2), ns(2.2)..<ns(3.3)])
    }

    @Test func aLineBreakInTheTextStartsACaption() {
        let captions = F.captions(translated([F.segment("First we open the panel\nand then the filter", from: 0, to: 4)]))
        #expect(captions.map(\.text) == ["First we open the panel", "and then the filter"])
        // Blank lines and spaces around them are one break.
        let spaced = F.captions(translated([F.segment("Hello  \n\n  everyone", from: 0, to: 2)]))
        #expect(spaced.map(\.text) == ["Hello", "everyone"])
    }

    @Test func capitalsAreTheCaptionsLanguages() {
        var style = CaptionStyle.default
        style.uppercase = true
        // The transcript is Spanish; the captions Turkish, where i is İ.
        let turkish = F.captions(translated([F.segment("istanbul ve izmir", from: 0, to: 2)], language: "tr", style: style))
        #expect(turkish.map(\.text) == ["İSTANBUL VE İZMİR"])
        let english = F.captions(translated([F.segment("istanbul and izmir", from: 0, to: 2)], language: "en", style: style))
        #expect(english.map(\.text) == ["ISTANBUL AND IZMIR"])
    }

    @Test func aCutInsideASegmentIsClosedAndOneOfMoreThanHalfOfItsWordsHidesIt() {
        // The segment over [1, 5) s holds the words whose middle is in it: palabra3 to palabra12, 10 words.
        // [2, 3) s cut: palabra5 to palabra7 with it, 7 of the 10 words kept, the cut closed.
        let inside = translated([F.segment("Hello.", from: 1, to: 5)], sequence: [F.clip(1, from: 0, to: 2), F.clip(2, from: 3, to: 30)])
        #expect(F.captions(inside).map(\.output) == [ns(1)..<ns(4.3)])
        // Half of its words kept (palabra8 to palabra12): still shown, from what is kept.
        let half = translated([F.segment("Hello.", from: 1, to: 5)], sequence: [F.clip(1, from: 0, to: 1), F.clip(2, from: 3, to: 30)])
        #expect(F.captions(half).map(\.output) == [ns(1)..<ns(3.3)])
        // Less than half (palabra8 is cut too, two thirds of it before 3.4 s): gone.
        let most = translated([F.segment("Hello.", from: 1, to: 5)], sequence: [F.clip(1, from: 0, to: 1), F.clip(2, from: 3.4, to: 30)])
        #expect(F.captions(most).isEmpty)
        // A cut before it moves it.
        let before = translated([F.segment("Hello.", from: 5, to: 6)], sequence: [F.clip(1, from: 0, to: 1), F.clip(2, from: 4, to: 30)])
        #expect(F.captions(before).map(\.output) == [ns(2)..<ns(3.3)])
    }

    @Test func whatIsSaidInASegmentDecidesNotItsSilences() {
        // A paragraph said in three sentences with two pauses of 4 s, one segment from its first word to its last.
        let words =
            F.words(["Abrimos", "el", "panel."]) + F.words(["Filtramos", "por", "mes."], from: 5.1) + F.words(["Y", "listo."], from: 10.2)
        let segment = F.segment("We open the panel and filter by month.", from: 0, to: 10.9)
        // The pauses shortened to 0.4 s: every word kept, but only 3.7 of the 10.9 s of the segment.
        let shortened = F.translated(
            F.document(sequence: [F.clip(1, from: 0, to: 1.3), F.clip(2, from: 4.9, to: 6.4), F.clip(3, from: 10, to: 30)], words: words),
            [segment])
        #expect(F.captions(shortened).map(\.output) == [0..<ns(4)])
        // The pauses kept and its words cut: 1 of its 3 words kept, though 3.5 of its 4.3 s are.
        let said = [F.word("uno", at: 1), F.word("dos", at: 1.4), F.word("tres", at: 5)]
        let cut = F.translated(
            F.document(sequence: [F.clip(1, from: 0, to: 0.9), F.clip(2, from: 1.8, to: 30)], words: said),
            [F.segment("One two three.", from: 1, to: 5.3)])
        #expect(F.captions(cut).isEmpty)
        // A blank word is not said: with "dos" blank, 1 of 2 is kept, half, and it is shown.
        var blank = cut
        blank.transcript?.takes[0].words[1].text = " "
        #expect(F.captions(blank).map(\.text) == ["One two three."])
    }

    @Test func aSegmentWithoutWordsIsHiddenByItsSpan() {
        // Over [12, 16) s, after the last word: half of its span kept is shown, less is not.
        let half = translated([F.segment("Music.", from: 12, to: 16)], sequence: [F.clip(1, from: 0, to: 13), F.clip(2, from: 15, to: 30)])
        #expect(F.captions(half).map(\.output) == [ns(12)..<ns(14.3)])
        let most = translated([F.segment("Music.", from: 12, to: 16)], sequence: [F.clip(1, from: 0, to: 13), F.clip(2, from: 15.2, to: 30)])
        #expect(F.captions(most).isEmpty)
    }

    @Test func eachWordPointsToTheWordSaidAtItsStart() {
        let document = F.translated(F.document(words: F.words(["Hola", "a", "todos"])), [F.segment("Hello everyone", from: 0, to: 1.1)])
        let captions = F.captions(document)
        #expect(captions.map(\.output) == [0..<ns(1.4)])
        let words = captions[0].lines.flatMap { $0 }
        #expect(words.map(\.text) == ["Hello", "everyone"])
        // From its start to the next's, by characters (5 and 8), the last to the caption's end: "everyone" starts at
        // 0.54 s, while "a" is said.
        let second = ns(1.4) * 5 / 13
        #expect(words.map(\.output) == [0..<second, second..<ns(1.4)])
        #expect(words.map(\.ref) == [TranscriptWordRef(take: 0, word: 0), TranscriptWordRef(take: 0, word: 1)])
        // A segment of the second take points to its words.
        let two = F.translated(
            F.withOtherTake(
                F.document(sequence: [F.clip(1, from: 0, to: 2)], words: F.words(["Hola"])), words: F.words(["chau", "chau"]),
                clips: [F.otherClip(1, from: 0, to: 2)]),
            [F.segment("Hello", from: 0, to: 0.3), F.segment("Bye bye", from: 0, to: 0.7, take: F.otherTakeID)])
        let refs = F.captions(two).map { $0.lines.flatMap { $0 }.map(\.ref) }
        #expect(refs == [[TranscriptWordRef(take: 0, word: 0)], [TranscriptWordRef(take: 1, word: 0), TranscriptWordRef(take: 1, word: 1)]])
        #expect(F.captions(two).map(\.output.lowerBound) == [0, ns(2)])
    }

    @Test func segmentsThatCannotBePlacedAreLeftOut() {
        // A document edited by hand may break the translation's rules: it is still drawn, without what cannot be placed.
        let inverted = TranslatedSegment(take: F.takeID, start: F.source(4), end: F.source(3), text: "Inverted", by: .device)
        let segments = [
            F.segment("Unknown take", from: 0, to: 1, take: "take-999"),
            inverted,
            F.segment("Empty range", from: 5, to: 5),
            F.segment("   ", from: 6, to: 7),
            F.segment("Later.", from: 8, to: 9),
            F.segment("Earlier.", from: 1, to: 2),
            F.segment("Overlapping.", from: 1.5, to: 2.5),
            F.segment("Not in the sequence", from: 0, to: 1, take: F.otherTakeID),
        ]
        let document = F.withOtherTake(translated(segments), words: F.words(["otra"]), clips: [])
        let captions = F.captions(document)
        #expect(captions.map(\.text) == ["Earlier.", "Overlapping.", "Later."])
        for (caption, next) in zip(captions, captions.dropFirst()) {
            #expect(caption.output.upperBound <= next.output.lowerBound && !caption.output.isEmpty)
        }
        // Without a transcript, none.
        var bare = translated([F.segment("Hello.", from: 0, to: 1)])
        bare.transcript = nil
        #expect(F.captions(bare).isEmpty)
    }

    @Test func withoutATranslationTheCaptionsAreCaptionLines1s() {
        // The words of the golden captions (`GoldenDocuments.spokenTranscript`), in American English.
        let words = GoldenDocuments.spokenWords.map {
            TranscriptWord(start: F.source($0.start), end: F.source($0.end), text: $0.text)
        }
        let document = F.document(words: words, language: "en-US")
        func caption(_ output: Range<Int64>, _ words: [(Int, String, Double)]) -> Caption {
            let line = words.enumerated().map { index, word in
                CaptionWord(
                    ref: TranscriptWordRef(take: 0, word: word.0), text: word.1,
                    output: ns(word.2)..<(index + 1 < words.count ? ns(words[index + 1].2) : output.upperBound))
            }
            return Caption(output: output, lines: [line], text: line.map(\.text).joined(separator: " "))
        }
        let expected = [
            caption(ns(0.3)..<ns(2.1), [(0, "Toma", 0.30), (1, "records", 0.66), (2, "your", 1.10), (3, "screen,", 1.32)]),
            caption(ns(2.6)..<ns(4.1), [(4, "your", 2.60), (5, "camera", 2.84), (6, "and", 3.24), (7, "voice.", 3.40)]),
        ]
        #expect(F.captions(document) == expected)
        // A translation changes them, and without it they are the same again.
        var translation = F.translated(document, language: "es", [F.segment("Toma graba tu pantalla,", from: 0.3, to: 1.8)])
        #expect(F.captions(translation).map(\.text) == ["Toma graba tu pantalla,"])
        translation.captions.translation = nil
        #expect(F.captions(translation) == expected)
    }
}
