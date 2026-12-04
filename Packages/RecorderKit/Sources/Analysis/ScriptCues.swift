// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A script with cue marks (`[[name]]`) split into the text that is shown and where each cue falls.
///
/// A cue is a point between two words: its index is how many words of `ScriptWords(display)` come before it, so it lines up
/// with the reader's and the voice's word position. A mark is `[[`, a name of `[A-Za-z0-9._-]+` and `]]`; a `[[` that is
/// not closed on the same line is plain text.
public struct ScriptCues: Equatable, Sendable {
    public enum Problem: Error, Equatable, Sendable {
        case duplicate(String)
        case invalidName(String)
    }

    /// The script without its marks. Taking a mark out leaves no double space and no space at the start or end of a line;
    /// line breaks stay.
    public let display: String
    /// Cue name → how many words of `ScriptWords(display)` come before it.
    public let cues: [String: Int]
    /// Cue names in script order.
    public let order: [String]

    public init(display: String, cues: [String: Int], order: [String]) {
        self.display = display
        self.cues = cues
        self.order = order
    }

    /// Strict: a repeated name or a mark with an invalid name is an error.
    public init(parsing raw: String) throws(Problem) {
        let parsed = ScriptCues.parse(raw)
        if let problem = parsed.problem { throw problem }
        self = parsed.cues
    }

    /// Tolerant, for the panel: an invalid mark stays as text and a repeated name keeps the first one.
    public static func lenient(_ raw: String) -> ScriptCues { parse(raw).cues }

    /// The last cue at or before word `word` (index <= `word`) and the first one after it (index > `word`).
    public func neighbors(at word: Int) -> (last: String?, next: String?) {
        var last: String?
        for name in order {
            guard let index = cues[name] else { continue }
            if index <= word { last = name } else { return (last, name) }
        }
        return (last, nil)
    }

    // MARK: - Parsing

    private static func parse(_ raw: String) -> (cues: ScriptCues, problem: Problem?) {
        let characters = Array(raw)
        var out: [Character] = []
        var marks: [(name: String, position: Int)] = []
        var seen: Set<String> = []
        var problem: Problem?

        func isBlank(_ c: Character) -> Bool { c == " " || c == "\t" }
        func atLineStart() -> Bool { out.last.map { $0.isNewline } ?? true }

        var i = 0
        while i < characters.count {
            guard characters[i] == "[", i + 1 < characters.count, characters[i + 1] == "[",
                let close = closing(in: characters, from: i + 2)
            else {
                out.append(characters[i])
                i += 1
                continue
            }
            let name = String(characters[(i + 2)..<close])
            guard isValid(name) else {
                if problem == nil { problem = .invalidName(name) }
                out.append(characters[i])
                i += 1
                continue
            }
            var next = close + 2
            if seen.contains(name) {
                if problem == nil { problem = .duplicate(name) }
            } else {
                seen.insert(name)
            }
            var peek = next
            while peek < characters.count, isBlank(characters[peek]) { peek += 1 }
            let endsLine = peek >= characters.count || characters[peek].isNewline
            if endsLine {
                next = peek
                while let last = out.last, isBlank(last) { out.removeLast() }
            } else if atLineStart() || out.last.map(isBlank) == true {
                next = peek
                var start = out.count
                while start > 0, isBlank(out[start - 1]) { start -= 1 }
                if start == 0 || out[start - 1].isNewline { out.removeSubrange(start...) }  // no space opens a line
            } else if !characters[next].isWhitespace {
                out.append(" ")  // "one[[x]]two" stays two words
            }
            for index in marks.indices where marks[index].position > out.count { marks[index].position = out.count }
            if !marks.contains(where: { $0.name == name }) { marks.append((name, out.count)) }
            i = next
        }
        let display = String(out)
        let words = ScriptWords(display).words
        var cues: [String: Int] = [:]
        var order: [String] = []
        for mark in marks {
            let offset = String(out[..<mark.position]).utf16.count
            cues[mark.name] = words.lazy.filter { $0.characters.upperBound <= offset }.count
            order.append(mark.name)
        }
        return (ScriptCues(display: display, cues: cues, order: order), problem)
    }

    /// Index of the `]]` that closes a mark opened before `start`, if the name does not run past the line.
    private static func closing(in characters: [Character], from start: Int) -> Int? {
        var j = start
        while j + 1 < characters.count {
            if characters[j].isNewline { return nil }
            if characters[j] == "]", characters[j + 1] == "]" { return j }
            j += 1
        }
        return nil
    }

    private static func isValid(_ name: String) -> Bool {
        !name.isEmpty
            && name.unicodeScalars.allSatisfy {
                ($0.value < 128) && (CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "_" || $0 == "-")
            }
    }
}
