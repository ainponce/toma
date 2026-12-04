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
