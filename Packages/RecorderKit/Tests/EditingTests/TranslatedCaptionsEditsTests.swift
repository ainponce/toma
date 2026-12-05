// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
// Not @testable: the app uses only the public API.
import Analysis
import Editing
import ProjectFormat

/// The captions of a translation (`translatedCaptions-1`) after the edits that come later (subtítulos traducidos design,
/// "Anclados a la fuente"): they move with the words, and a segment mostly cut is no longer shown.

/// "Hola" [0, 0.5) s, "a" [2, 2.5) s and "todos." [3, 3.5) s over one clip of the take, translated by two segments.
private func translated() -> EditDocument {
    var document = BySource.document(
        [BySource.clip(1, 0, 30)], words: [BySource.word("Hola", 0, 0.5), BySource.word("a", 2, 2.5), BySource.word("todos.", 3, 3.5)])
    document.captions.translation = CaptionTranslation(
        from: "es-MX", language: "en",
        segments: [
            TranslatedSegment(take: BySource.takeID, start: BySource.at(0), end: BySource.at(0.5), text: "Hello", by: .device),
            TranslatedSegment(take: BySource.takeID, start: BySource.at(2), end: BySource.at(3.5), text: "everyone.", by: .device),
        ])
    return document
}

private func captions(_ document: EditDocument) -> [Caption] {
    CaptionLines.captions(of: document, timeMap: TimeMap(sequence: document.sequence), outputSize: SIMD2(1920, 1080))
}

@Test func shortenedPausesMoveTheTranslatedCaptions() throws {
    let document = translated()
    #expect(captions(document).map(\.output.lowerBound) == [0, 2_000_000_000])
    let step = try #require(
        TranscriptCommands.shortenPauses(document, threshold: 1_000_000_000, takeBounds: [:], makeID: BySource.newIDs)
    ).get()
    let edited = try BySource.applying(step, to: document)
    // The pause of 1.5 s after "Hola" is 0.4 s now: "everyone." starts 1.1 s earlier, and "Hello" ends before it.
    let moved = captions(edited)
    #expect(moved.map(\.text) == ["Hello", "everyone."])
    #expect(moved.map(\.output) == [0..<800_000_000, 900_000_000..<2_700_000_000])
}

@Test func aTranslatedSentenceMostlyCutIsGone() throws {
    let document = translated()
    let step = try #require(TranscriptCommands.cut(document, take: 0, words: 1...2, takeBounds: [:], makeID: BySource.newIDs)).get()
    #expect(captions(try BySource.applying(step, to: document)).map(\.text) == ["Hello"])
}

/// The words of `text`, 0.35 s each and 0.4 s apart from `from`, and where the last one ends.
private func said(_ text: String, from: Double) -> [TranscriptWord] {
    text.split(separator: " ").enumerated().map { BySource.word(String($1), from + Double($0) * 0.4, from + Double($0) * 0.4 + 0.35) }
}

private func seconds(_ time: HostTime) -> Double { Double(time.nanoseconds - BySource.origin.nanoseconds) / 1e9 }

@Test func pausesShortenedInsideAParagraphKeepItsCaption() throws {
    // A paragraph of three sentences with two pauses of 4 s (the agent waits with `toma script hold`); its caption has
    // one sentence, so the paragraph is one segment over its pauses.
    let first = said("Abrimos el panel de ventas.", from: 0.5)
    let second = said("Filtramos por el último mes.", from: 6.5)
    let third = said("Y vemos los pedidos.", from: 12.5)
    let next = said("Ahora el detalle del cliente.", from: 15.5)
    var document = BySource.document([BySource.clip(1, 0, 30)], words: first + second + third + next)
    let script = [
        ScriptCaption(
            said: "Abrimos el panel de ventas. Filtramos por el último mes. Y vemos los pedidos.",
            caption: "We open the sales panel and filter by last month to see the orders."),
        ScriptCaption(said: "Ahora el detalle del cliente.", caption: "Now the customer's detail."),
    ]
    let alignment = try ScriptCaptionAlignment.align(script, document: document, timeMap: TimeMap(sequence: document.sequence))
    #expect(alignment.segments.map { seconds($0.start) } == [0.5, 15.5])
    document.captions.translation = CaptionTranslation(from: "es-MX", language: "en", segments: alignment.segments)
    func texts(_ captions: [Caption]) -> [String] { captions.map { $0.text.replacingOccurrences(of: "\n", with: " ") } }
    let both = ["We open the sales panel and filter by last month to see the orders.", "Now the customer's detail."]
    #expect(texts(captions(document)) == both)
    let step = try #require(
        TranscriptCommands.shortenPauses(document, threshold: 1_200_000_000, takeBounds: [:], makeID: BySource.newIDs)
    ).get()
    let edited = try BySource.applying(step, to: document)
    // Each pause is 0.4 s now: the paragraph lasts less than half of its source, every word of it kept, and it is shown.
    let moved = captions(edited)
    #expect(texts(moved) == both)
    #expect(moved.first?.output.lowerBound == 500_000_000)
}

@Test func aSentenceTranslatedAfterShortenPausesIsShown() throws {
    // "Y ahora", a pause of 5 s, "vemos los pedidos del mes.": shortened first, the pause is 0.4 s and one sentence is over it.
    var document = BySource.document(
        [BySource.clip(1, 0, 30)], words: said("Y ahora", from: 0.5) + said("vemos los pedidos del mes.", from: 6.3))
    let step = try #require(
        TranscriptCommands.shortenPauses(document, threshold: 1_200_000_000, takeBounds: [:], makeID: BySource.newIDs)
    ).get()
    document = try BySource.applying(step, to: document)
    let units = TranslationUnits.sentences(of: document, timeMap: TimeMap(sequence: document.sequence))
    #expect(units.map(\.text) == ["Y ahora vemos los pedidos del mes."])
    document.captions.translation = CaptionTranslation(
        from: "es-MX", language: "en",
        segments: units.map {
            TranslatedSegment(take: $0.take, start: $0.source.lowerBound, end: $0.source.upperBound, text: "And now we see the month's orders.", by: .device)
        })
    // Most of its source is the pause cut, but none of its words: it is shown.
    #expect(captions(document).map(\.text) == ["And now we see the month's orders."])
}
