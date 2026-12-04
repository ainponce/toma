// SPDX-License-Identifier: GPL-3.0-or-later
import Testing

@testable import Analysis

@Suite struct ScriptCuesTests {
    @Test func repsScriptSplitsIntoTextAndCues() throws {
        let raw = "[[01-intro]] We sell… [[rep]]GDPR says no. Done.[[end]]"
        let cues = try ScriptCues(parsing: raw)
        #expect(cues.display == "We sell… GDPR says no. Done.")
        #expect(cues.order == ["01-intro", "rep", "end"])
        #expect(cues.cues == ["01-intro": 0, "rep": 2, "end": 6])
        #expect(cues.cues["end"] == ScriptWords(cues.display).words.count)
    }

    @Test func wordCountIsTheSameWithAndWithoutMarks() throws {
        let raw = "Hola[[a]]mundo, [[b]] qué tal [[c]]\n[[d]]\n  [[e]]  Adiós [[f]]  \nfin"
        let cues = try ScriptCues(parsing: raw)
        #expect(ScriptWords(cues.display).words.count == 6)
        #expect(cues.display == "Hola mundo, qué tal\n\nAdiós\nfin")
        #expect(cues.cues == ["a": 1, "b": 2, "c": 4, "d": 4, "e": 4, "f": 5])
    }

    @Test func accentsAndMarksOnTheirOwnLines() throws {
        let cues = try ScriptCues(parsing: "Canción número uno.\n[[dos]]\nSegunda canción, ¿está?\n[[fin]]")
        #expect(cues.display == "Canción número uno.\n\nSegunda canción, ¿está?\n")
        #expect(cues.cues == ["dos": 3, "fin": 6])
        #expect(ScriptWords(cues.display).words.count == 6)
    }

    @Test func removingAMarkLeavesNoDoubleOrEdgeSpaces() throws {
        #expect(try ScriptCues(parsing: "a [[x]] b").display == "a b")
        #expect(try ScriptCues(parsing: "  [[x]]  b").display == "b")
        #expect(try ScriptCues(parsing: "a [[x]]").display == "a")
        #expect(try ScriptCues(parsing: "a[[x]] \nb").display == "a\nb")
    }

    @Test func invalidNameIsAnErrorWhenStrictAndTextWhenLenient() {
        #expect(throws: ScriptCues.Problem.invalidName("bad name")) { try ScriptCues(parsing: "a [[bad name]] b") }
        #expect(throws: ScriptCues.Problem.invalidName("")) { try ScriptCues(parsing: "a [[]] b") }
        #expect(throws: ScriptCues.Problem.invalidName("ñ")) { try ScriptCues(parsing: "a [[ñ]] b") }
        let lenient = ScriptCues.lenient("a [[bad name]] b [[ok]] c")
        #expect(lenient.display == "a [[bad name]] b c")
        #expect(lenient.cues == ["ok": 4])
    }

    @Test func repeatedNameIsAnErrorWhenStrictAndKeepsTheFirstWhenLenient() {
        #expect(throws: ScriptCues.Problem.duplicate("x")) { try ScriptCues(parsing: "[[x]] a [[x]] b") }
        let lenient = ScriptCues.lenient("[[x]] a [[x]] b")
        #expect(lenient.display == "a b")
        #expect(lenient.cues == ["x": 0])
        #expect(lenient.order == ["x"])
    }

    @Test func unclosedOpeningIsText() throws {
        let cues = try ScriptCues(parsing: "a [[b c\n[[d]] e]] f")
        #expect(cues.display == "a [[b c\ne]] f")
        #expect(cues.cues == ["d": 3])
    }

    @Test func neighborsAreTheLastAtOrBeforeAndTheNextAfter() throws {
        let cues = try ScriptCues(parsing: "[[a]] one two [[b]] three [[c]] four")
        #expect(cues.cues == ["a": 0, "b": 2, "c": 3])
        #expect(cues.neighbors(at: 0) == (last: "a", next: "b"))
        #expect(cues.neighbors(at: 1) == (last: "a", next: "b"))
        #expect(cues.neighbors(at: 2) == (last: "b", next: "c"))
        #expect(cues.neighbors(at: 4) == (last: "c", next: nil))
        let none = ScriptCues.lenient("one two")
        #expect(none.neighbors(at: 1) == (last: nil, next: nil))
        let later = ScriptCues.lenient("one [[x]] two")
        #expect(later.neighbors(at: 0) == (last: nil, next: "x"))
    }
}
