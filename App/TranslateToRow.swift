// SPDX-License-Identifier: GPL-3.0-or-later
import ProjectFormat
import SwiftUI
import Transcription

/// "Translate To", under "Show Captions" (subtítulos traducidos design, "Editor"): a menu with "Don't Translate" and the
/// languages this Mac translates to from the transcript's, found when the row appears and when that language changes.
/// Choosing one translates on this Mac (a spinner, the menu off meanwhile) and puts it in one step; "Don't Translate"
/// takes it away. With a translation the menu says its language, and "(from the script)" when a segment came from the
/// script. Why it failed, or how to add languages when there are none, is a note under the row.
struct TranslateToRow: View {
    let model: EditorModel
    let translation: CaptionTranslation?

    /// The languages this Mac translates to, `nil` until they are found.
    @State private var targets: [String]?
    @State private var work: Task<Void, Never>?
    @State private var failure: String?

    /// The menu's choice for "Don't Translate".
    private static let none = ""

    private var language: String? { model.document?.transcript?.language }
    private var isTranslating: Bool { work != nil }

    var body: some View {
        if let language {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Translate To")
                    Spacer(minLength: 8)
                    if isTranslating {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(Text("Translating"))
                    }
                    Picker("Translate To", selection: Binding(get: { current }, set: choose)) {
                        Text("Don't Translate").tag(Self.none)
                        ForEach(options) { option in
                            Text(verbatim: option.title).tag(option.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .disabled(targets == nil || isTranslating || !model.canEdit)
                }
                if let note {
                    CaptionsNote(verbatim: note.text, warning: note.warning)
                }
            }
            .task(id: language) { targets = await TranslationLanguages.installedTargets(from: language) }
            .onDisappear {
                work?.cancel()
                work = nil
            }
        }
    }

    private var current: String { translation?.language ?? Self.none }

    private struct Option: Identifiable {
        let id: String
        let title: String
    }

    /// The languages to choose, by their names; the current translation's among them even if its pair was removed since.
    private var options: [Option] {
        var ids = targets ?? []
        if let translation, !ids.contains(translation.language) { ids.append(translation.language) }
        return ids.map { id in
            var title = Locale.current.localizedString(forIdentifier: id) ?? id
            if let translation, translation.language == id, translation.segments.contains(where: { $0.by == .script }) {
                title = String(
                    format: String(
                        localized: "%@ (from the script)",
                        comment: "The Captions tab: the language of the translation, when some of its captions came from the script"),
                    title)
            }
            return Option(id: id, title: title)
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private var note: (text: String, warning: Bool)? {
        if let failure { return (failure, true) }
        if let targets, targets.isEmpty, translation == nil {
            return (
                String(
                    localized:
                        "To translate, add languages in System Settings › General › Language & Region › Translation Languages.",
                    comment: "The Captions tab: no language to translate the captions to is on this Mac, and where to add one"),
                false
            )
        }
        return nil
    }

    private func choose(_ id: String) {
        guard id != current, !isTranslating else { return }
        failure = nil
        guard id != Self.none else {
            model.removeCaptionTranslation()
            return
        }
        work = Task {
            let reason = await model.translateCaptions(to: id)
            guard !Task.isCancelled else { return }
            failure = reason
            work = nil
        }
    }
}
