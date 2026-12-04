// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
// Not @testable: the app uses only the public API.
import Editing
import ProjectFormat

/// The captions' language (subtítulos traducidos design): the translation put, replaced and taken away as one `set` of
/// the whole `/captions/translation`, labelled `captions.translation`.

private func translation(_ text: String, language: String = "en") -> CaptionTranslation {
    CaptionTranslation(
        from: "es-MX", language: language,
        segments: [TranslatedSegment(take: BySource.takeID, start: BySource.at(0), end: BySource.at(0.5), text: text, by: .device)])
}

private func transcribed() -> EditDocument {
    BySource.document([BySource.clip(1, 0, 30)], words: [BySource.word("Hola", 0, 0.5)])
}

@Test func aTranslationIsPutReplacedAndTakenAwayWhole() throws {
    let document = transcribed()
    let pointer = try JSONPointer(CaptionCommands.translationTarget)

    let put = try #require(CaptionCommands.setTranslation(translation("Hello"), in: document))
    #expect(put.label == .captionsTranslation && put.label.rawValue == "captions.translation")
    #expect(put.target == "/captions/translation")
    #expect(put.changes == [.set(path: pointer, before: .null, after: try JSONValue(encoding: translation("Hello")))])
    #expect(put.changes == [try #require(document.setChange(CaptionCommands.translationTarget, translation("Hello")))])
    let translated = try document.applying(put.changes)
    #expect(translated.captions.translation == translation("Hello"))
    #expect(DocumentRules.problems(in: translated).isEmpty)

    // The same again changes nothing.
    #expect(CaptionCommands.setTranslation(translation("Hello"), in: translated) == nil)

    let replaced = try #require(CaptionCommands.setTranslation(translation("Hi", language: "en-GB"), in: translated))
    #expect(replaced.label == .captionsTranslation)
    #expect(
        replaced.changes == [
            .set(path: pointer, before: try JSONValue(encoding: translation("Hello")), after: try JSONValue(encoding: translation("Hi", language: "en-GB")))
        ])
    #expect(try translated.applying(replaced.changes).captions.translation == translation("Hi", language: "en-GB"))
    #expect(replaced.changes == [try #require(translated.setChange(CaptionCommands.translationTarget, translation("Hi", language: "en-GB")))])

    // Taken away: the same label, back to `null`, the inverse of putting it.
    let removed = try #require(CaptionCommands.setTranslation(nil, in: translated))
    #expect(removed.label == .captionsTranslation && removed.target == "/captions/translation")
    #expect(removed.changes == put.changes.map(\.inverse))
    #expect(removed.changes == [try #require(translated.setChange(CaptionCommands.translationTarget, CaptionTranslation?.none))])
    #expect(try translated.applying(removed.changes) == document)
    #expect(CaptionCommands.setTranslation(nil, in: document) == nil)
}
