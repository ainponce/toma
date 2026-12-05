// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The language of a script for `toma script set` when none was given.
enum ScriptLanguage {
    /// `detected` (the language the script is written in) with the region of the Mac: the first of `preferred` (the Mac's
    /// languages, in order) when it is of the same language and the same script (`zh-Hans` is not `zh-Hant-TW`), so `es`
    /// on a Mac in es-AR is `es-AR`; otherwise `detected`.
    static func regional(detected: String, preferred: [String]) -> String {
        guard let first = preferred.first else { return detected }
        let language = Locale.Language(identifier: detected)
        guard let code = language.languageCode, Locale.Language(identifier: first).languageCode == code else { return detected }
        // The script of each, written or the one the language is written in by default.
        guard script(of: language) == script(of: Locale.Language(identifier: first)) else { return detected }
        return first
    }

    /// The script of `language`: the one it says, else the one it is written in by default (`es` is `Latn`, `zh` is `Hans`).
    private static func script(of language: Locale.Language) -> String? {
        Locale.Language(identifier: language.maximalIdentifier).script?.identifier
    }
}
