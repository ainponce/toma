// SPDX-License-Identifier: GPL-3.0-or-later
import Analysis
import Editing
import Foundation
import ProjectFormat

extension TomaProject {
    /// `translateCaptions{language, script?}` (subtítulos traducidos design): the captions' translation worked out on the
    /// document as it is (`CaptionTranslationWork`, with `environment.translator`, which never downloads a language),
    /// then put in one step (`CaptionCommands.setTranslation`, `captions.translation`), as `runTranscription` puts a
    /// transcript.
    ///
    /// - What it checks, and what this Mac cannot do, throws before anything is written.
    /// - The edit session (and `edit.lock`) opens only when the translation changes the document: the same translation
    ///   again is `changed: false`, and writes nothing. `locked` if the app took the project meanwhile.
    /// - The step is made again on the session's document, with the translation already worked out.
    /// - The result says the command's warnings: the paragraphs not heard, and the words outside the script translated on
    ///   this Mac or left without captions.
    func runTranslation(language: String, script: [ScriptCaption]?) async throws -> CommandResult {
        let document = self.document
        let (translation, warnings) = try await CaptionTranslationWork.translation(
            language: language, script: script, document: document, timeMap: TimeMap(sequence: document.sequence),
            translator: environment.translator)
        // Nothing written for a translation that changes nothing, of the document as it is now.
        guard await Self.translationStep(translation, in: self.document) != nil else {
            return result("translateCaptions", changed: false, label: nil, created: nil, warnings: warnings)
        }
        // The session opens now, and its document is the one the step is made of.
        let session = try await editableSession()
        while true {
            let revision = session.revision
            let step = await Self.translationStep(translation, in: session.document)
            // Another call changed the document while the step was made: from the document as it is now.
            guard session.revision == revision else { continue }
            guard let step else { return result("translateCaptions", changed: false, label: nil, created: nil, warnings: warnings) }
            return try await perform(step, command: "translateCaptions", created: nil, in: session, warnings: warnings)
        }
    }

    /// `CaptionCommands.setTranslation` of `translation` in `document`, off the main actor: it encodes the document.
    private nonisolated static func translationStep(_ translation: CaptionTranslation, in document: EditDocument) async -> EditStep? {
        await Task.detached { CaptionCommands.setTranslation(translation, in: document) }.value
    }
}
