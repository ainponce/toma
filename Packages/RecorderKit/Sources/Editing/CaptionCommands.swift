// SPDX-License-Identifier: GPL-3.0-or-later
import ProjectFormat

/// The commands of the captions' language (subtítulos traducidos design): the translation over the transcript
/// (`CaptionPlan.translation`), put, replaced and taken away whole, as a pure function of the document.
public enum CaptionCommands {
    /// The pointer of the translation, the target of its steps.
    public static let translationTarget = "/captions/translation"

    /// The step that makes the captions' translation `translation`; `nil` takes it away, back to the captions in the
    /// language spoken. One `set` of the whole `/captions/translation` (from `null` when there is none, to `null` when it
    /// goes), labelled `captions.translation` for both, its target that pointer. `nil` when it changes nothing.
    ///
    /// The change is the one `EditDocument.setChange` makes, built from the two values alone: a translation writes every
    /// field, so its JSON is what the document writes, and the document is not encoded (with 20 000 segments it is
    /// megabytes).
    public static func setTranslation(_ translation: CaptionTranslation?, in document: EditDocument) -> EditStep? {
        guard translation != document.captions.translation,
            let before = try? JSONValue(encoding: document.captions.translation),
            let after = try? JSONValue(encoding: translation)
        else { return nil }
        let change = EditChange.set(path: JSONPointer(components: ["captions", "translation"]), before: before, after: after)
        return EditStep(label: .captionsTranslation, target: translationTarget, changes: [change])
    }
}
