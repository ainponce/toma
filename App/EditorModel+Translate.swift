// SPDX-License-Identifier: GPL-3.0-or-later
import Editing
import Foundation
import ProjectAPI
import ProjectFormat
import Transcription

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
            // An undo of its own, never joined to the step of a burst before it ("Don't Translate" a moment later).
            perform(step, joiningBurst: false)
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            return Self.translationFailure(error)
        }
    }

    /// "Don't Translate": the captions go back to the language spoken.
    func removeCaptionTranslation() {
        guard canEdit, let document, let step = CaptionCommands.setTranslation(nil, in: document) else { return }
        perform(step, joiningBurst: false)
    }

    /// The languages this Mac translates to from `language`, looked up once for each and kept in `translationTargets`.
    func findTranslationTargets(from language: String) async {
        guard translationTargets[language] == nil else { return }
        let found = await TranslationLanguages.installedTargets(from: language)
        guard !Task.isCancelled else { return }
        translationTargets[language] = found
    }

    /// Translates the captions into `language` in a task of the model (folding the Style tab leaves it running), with the
    /// spinner and the failure in `isTranslatingCaptions` and `captionTranslationFailure`.
    func startCaptionTranslation(to language: String) {
        guard captionTranslationTask == nil else { return }
        captionTranslationFailure = nil
        isTranslatingCaptions = true
        captionTranslationTask = Task { [weak self] in
            guard let self else { return }
            let reason = await translateCaptions(to: language)
            if !Task.isCancelled { captionTranslationFailure = reason }
            isTranslatingCaptions = false
            captionTranslationTask = nil
        }
    }

    /// The sentence of a translation that failed: the Mac's missing languages say how to add them; the rest, the API's
    /// own reason without the command's name.
    private static func translationFailure(_ error: APIError) -> String {
        if error.code == .notAvailable, captionTranslator == nil { return String(
                localized: "Translating captions needs macOS 26.",
                comment: "The Captions tab: the note under Translate To before macOS 26, which has no translation on this Mac") }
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
