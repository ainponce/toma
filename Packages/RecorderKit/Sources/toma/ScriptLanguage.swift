// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The language of a script for `toma script set` when none was given.
enum ScriptLanguage {
    /// `detected` (the language the script is written in) with the region of the Mac: the first of `preferred` (the Mac's
    /// languages, in order) when it is of the same language, so `es` on a Mac in es-AR is `es-AR`; otherwise `detected`.
    static func regional(detected: String, preferred: [String]) -> String {
        guard let first = preferred.first else { return detected }
        let code = Locale.Language(identifier: detected).languageCode
        guard code != nil, Locale.Language(identifier: first).languageCode == code else { return detected }
        return first
    }
}
