// SPDX-License-Identifier: GPL-3.0-or-later
import Editing
import Foundation
import ProjectAPI
import ProjectFormat

/// The captions' translation from the editor (subtítulos traducidos design, "Editor"): the same work and the same step as
/// the `translateCaptions` command, done here in the automatic mode (on this Mac, no script).
extension EditorModel {
    /// Translates the captions into `language` on this Mac and puts the result in the document, one step for ⌘Z. Returns
    /// the sentence of why it could not, `nil` when it is done, when it left nothing to change, or when the task was
    /// cancelled or the document went another way meanwhile (a new transcript in another language).
    func translateCaptions(to language: String) async -> String? {
        guard canEdit, let document else { return nil }
        do {
            let (translation, _) = try await CaptionTranslationWork.translation(
                language: language, script: nil, document: document, timeMap: TimeMap(sequence: document.sequence),
                translator: Self.captionTranslator)
            guard !Task.isCancelled, canEdit, let now = self.document, now.transcript?.language == translation.from,
                let step = CaptionCommands.setTranslation(translation, in: now)
            else { return nil }
            perform(step)
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            return Self.translationFailure(error)
        }
    }

    /// "Don't Translate": the captions go back to the language spoken.
    func removeCaptionTranslation() {
        guard canEdit, let document, let step = CaptionCommands.setTranslation(nil, in: document) else { return }
        perform(step)
    }

    /// The sentence of a translation that failed: the Mac's missing languages say how to add them; the rest, the API's
    /// own reason without the command's name.
    private static func translationFailure(_ error: APIError) -> String {
        if error.code == .notAvailable { return String(
                localized: "To translate, add languages in System Settings › General › Language & Region › Translation Languages.",
                comment: "The Captions tab: no language to translate the captions to is on this Mac, and where to add one") }
        let prefix = "translateCaptions: "
        let reason = error.message.hasPrefix(prefix) ? String(error.message.dropFirst(prefix.count)) : error.message
        return String(
            format: String(
                localized: "Couldn't translate: %@", comment: "The Captions tab: the translation of the captions failed, and why"),
            reason)
    }
}
