// SPDX-License-Identifier: GPL-3.0-or-later
import Analysis
import Editing
import Foundation
import ProjectFormat
import RecorderKitTestSupport
import Testing
import Transcription
@testable import ProjectAPI

/// `translateCaptions` and `removeCaptionTranslation` without the app (subtítulos traducidos design): the captions'
/// translation worked out with a translator of the test's (`FakeCaptionTranslator`: Apple's is never called) and put in
/// one step, `captions.translation`. The project's made-up transcript (`FakeTranscript`, 10 s) says two sentences:
/// "Uno dos tres cuatro cinco seis siete ocho nueve diez once doce." (words 0 to 11) and, after a pause, "Trece catorce
/// quince dieciséis diecisiete dieciocho diecinueve eh" (words 12 to 19).
@MainActor @Suite struct APITranslateTests {
    static let first = "Uno dos tres cuatro cinco seis siete ocho nueve diez once doce."
    static let second = "Trece catorce quince dieciséis diecisiete dieciocho diecinueve eh"
    /// The second sentence as it is sent to be translated: without its filler word ("eh", `fillers-1`).
    static let secondSent = "Trece catorce quince dieciséis diecisiete dieciocho diecinueve"

    /// The text sent to be translated leaves out the filler words, keeping the end of a sentence one carried.
    @Test func fillersAreNotTranslated() {
        #expect(CaptionTranslationWork.withoutFillers("Uno eh dos.", language: "es-MX") == "Uno dos.")
        #expect(CaptionTranslationWork.withoutFillers("Uno dos eh.", language: "es-MX") == "Uno dos.")
        #expect(CaptionTranslationWork.withoutFillers("Uno, eh?", language: "es") == "Uno,")
        #expect(CaptionTranslationWork.withoutFillers("Eh, mm…", language: "es-AR").isEmpty)
        #expect(CaptionTranslationWork.withoutFillers("Um we start here.", language: "en-US") == "we start here.")
        #expect(CaptionTranslationWork.withoutFillers("Eh bien.", language: "fr") == "Eh bien.")
    }

    @Test func theMacTranslatesEachSentenceInOneStep() async throws {
        try await withTemporaryDirectory { dir in
            var environment = APIFixtures.environment(in: dir)
            let translator = FakeCaptionTranslator()
            environment.translator = translator
            let url = try await APIFixtures.transcribed(in: dir, environment: environment)
            let project = try await TomaProject.open(url, mode: .edit, environment: environment)
            let words = try #require(project.document.transcript?.takes.first?.words)

            let result = try await project.apply(.translateCaptions(language: "en", script: nil))
            #expect(result.changed && result.label == "captions.translation" && result.undo == "captions.translation")
            #expect(result.via == .project && result.warnings == nil)
            // One batch, sentence by sentence, from the transcript's language.
            #expect(translator.calls.map(\.texts) == [[Self.first, Self.secondSent]])
            #expect(translator.calls.map(\.from) == ["es-MX"] && translator.calls.map(\.to) == ["en"])
            let translation = try #require(project.document.captions.translation)
            #expect(translation.from == "es-MX" && translation.language == "en")
            #expect(
                translation.segments == [
                    TranslatedSegment(take: "take-001", start: words[0].start, end: words[11].end, text: "[en] " + Self.first, by: .device),
                    TranslatedSegment(take: "take-001", start: words[12].start, end: words[19].end, text: "[en] " + Self.secondSent, by: .device),
                ])
            // The transcript stays in the language spoken.
            #expect(project.document.transcript?.takes.first?.words == words)
            guard case let .do(_, _, label, _, _)? = try APIFixtures.logEntries(url).last else {
                Issue.record("the last line of the log is no step")
                return
            }
            #expect(label == "captions.translation")

            // The same again changes nothing, and writes nothing.
            let lines = try APIFixtures.logEntries(url).count
            let again = try await project.apply(.translateCaptions(language: "en", script: nil))
            #expect(!again.changed && again.label == nil)
            #expect(try APIFixtures.logEntries(url).count == lines)

            // Another language replaces it, as BCP 47.
            let british = try await project.apply(.translateCaptions(language: "en_GB", script: nil))
            #expect(british.changed && project.document.captions.translation?.language == "en-GB")

            // Taken away: one step with the same label; once more changes nothing.
            let removed = try await project.apply(.removeCaptionTranslation)
            #expect(removed.changed && removed.label == "captions.translation")
            #expect(project.document.captions.translation == nil)
            #expect(try await !project.apply(.removeCaptionTranslation).changed)

            // Each is an undo of its own.
            #expect(try await project.undo().label == "captions.translation")
            #expect(project.document.captions.translation?.language == "en-GB")
            #expect(try await project.undo().label == "captions.translation")
            #expect(project.document.captions.translation == translation)
            #expect(try await project.undo().label == "captions.translation")
            #expect(project.document.captions.translation == nil)
            await project.close()
        }
    }

    /// Before macOS 26, a pair to download and a pair the Mac does not translate: `notAvailable`, with what to do, before
    /// anything is written, and nothing is downloaded nor translated.
    @Test func whatTheMacCannotTranslateIsNotAvailable() async throws {
        try await withTemporaryDirectory { dir in
            let url = try await APIFixtures.transcribed(in: dir, environment: APIFixtures.environment(in: dir))
            let before = try treeHash(url)
            let downloadable = FakeCaptionTranslator(status: .downloadable)
            let unsupported = FakeCaptionTranslator(status: .unsupported)
            let cases: [(FakeCaptionTranslator?, String)] = [
                (nil, "translating captions needs macOS 26"),
                (
                    downloadable,
                    "the translation from es-MX to en is not on this Mac: download it in "
                        + "System Settings ▸ General ▸ Language & Region ▸ Translation Languages"
                ),
                (unsupported, "this Mac does not translate es-MX to en"),
            ]
            for (translator, message) in cases {
                var environment = APIFixtures.environment(in: dir)
                environment.translator = translator
                let project = try await TomaProject.open(url, mode: .edit, environment: environment)
                let error = await APIFixtures.apiError { _ = try await project.apply(.translateCaptions(language: "en", script: nil)) }
                #expect(error == APIError(.notAvailable, message))
                #expect(project.document.captions.translation == nil)
                await project.close()
                #expect(translator?.calls.isEmpty ?? true)
            }
            #expect(try treeHash(url) == before)
        }
    }

    /// What the warning counts is what is sent: the words left after the fillers, and a unit of fillers only is none.
    @Test func theUnitsSentAreCountedWithoutFillers() {
        let range = HostTime(nanoseconds: 0)..<HostTime(nanoseconds: 1_000_000_000)
        let units = [
            TranslationUnit(take: "take-001", source: range, text: "Eh, mm…", words: 2),
            TranslationUnit(take: "take-001", source: range, text: "Uno eh dos tres eh", words: 5),
        ]
        let sent = CaptionTranslationWork.withoutFillers(units, language: "es-MX")
        #expect(sent.map(\.text) == ["Uno dos tres"] && sent.map(\.words) == [3])
    }

    @Test func whatIsAskedIsChecked() async throws {
        try await withTemporaryDirectory { dir in
            var environment = APIFixtures.environment(in: dir)
            let translator = FakeCaptionTranslator()
            environment.translator = translator
            // Without a transcript.
            let blank = try await APIFixtures.package(in: dir, name: "Blank").package.url
            let untranscribed = try await TomaProject.open(blank, mode: .edit, environment: environment)
            let none = await APIFixtures.apiError { _ = try await untranscribed.apply(.translateCaptions(language: "en", script: nil)) }
            #expect(none?.code == .refused && none?.message.contains("transcribe it first") == true)
            await untranscribed.close()

            let url = try await APIFixtures.transcribed(in: dir, environment: environment)
            let before = try treeHash(url)
            let project = try await TomaProject.open(url, mode: .edit, environment: environment)
            func error(_ command: ProjectCommand) async -> APIError? {
                await APIFixtures.apiError { _ = try await project.apply(command) }
            }
            for language in ["", "  ", "!!"] {
                #expect(await error(.translateCaptions(language: language, script: nil))?.code == .invalidCommand, "\(language)")
            }
            // The transcript's language, whatever its region.
            for language in ["es", "es-AR", "es_MX"] {
                let same = await error(.translateCaptions(language: language, script: nil))
                #expect(same?.code == .invalidCommand && same?.message.hasPrefix("the captions are already in es") == true)
            }
            let paragraph = ScriptCaption(said: "Uno dos tres", caption: "One two three")
            #expect(await error(.translateCaptions(language: "en", script: []))?.code == .invalidCommand)
            let tooMany = [ScriptCaption](repeating: paragraph, count: CaptionTranslationWork.scriptLimit + 1)
            #expect(await error(.translateCaptions(language: "en", script: tooMany))?.code == .invalidCommand)
            let empty = await error(.translateCaptions(language: "en", script: [paragraph, ScriptCaption(said: " \n", caption: "x")]))
            #expect(empty?.code == .invalidCommand && empty?.message.contains("paragraph 2") == true)
            // A `said` of only cue marks says nothing either.
            let marks = await error(.translateCaptions(language: "en", script: [paragraph, ScriptCaption(said: "[[inicio]]", caption: "x")]))
            #expect(marks?.code == .invalidCommand && marks?.message.contains("paragraph 2") == true)
            #expect(translator.calls.isEmpty)
            await project.close()
            #expect(try treeHash(url) == before)

            // Reading only, it is refused before anything.
            let reading = try await TomaProject.open(url, mode: .read, environment: environment)
            #expect(await APIFixtures.apiError { _ = try await reading.apply(.translateCaptions(language: "en", script: nil)) }?.code == .refused)
            #expect(await APIFixtures.apiError { _ = try await reading.apply(.removeCaptionTranslation) }?.code == .refused)
            await reading.close()
        }
    }

    /// Puntos a vigilar 3: a paragraph skipped and a sentence improvised. The others keep their times, the one skipped
    /// is said in a warning, and what was improvised is translated on this Mac.
    @Test func aScriptWithAParagraphSkippedAndOneImprovised() async throws {
        try await withTemporaryDirectory { dir in
            var environment = APIFixtures.environment(in: dir)
            let translator = FakeCaptionTranslator()
            environment.translator = translator
            let url = try await APIFixtures.transcribed(in: dir, environment: environment)
            let project = try await TomaProject.open(url, mode: .edit, environment: environment)
            let words = try #require(project.document.transcript?.takes.first?.words)
            let script = [
                ScriptCaption(said: "Uno dos tres cuatro cinco seis.", caption: "One two three four five six."),
                ScriptCaption(said: "[[pie]] Esto no se dijo nunca en la toma.", caption: "This was never said."),
                ScriptCaption(said: "Siete ocho nueve diez once doce.", caption: "Seven eight nine ten eleven twelve."),
            ]
            let result = try await project.apply(.translateCaptions(language: "en", script: script))
            #expect(result.changed && result.label == "captions.translation")
            #expect(
                result.warnings == [
                    #"paragraph 2 was not heard: "Esto no se dijo nunca en…""#, "7 words outside the script were translated on this Mac",
                ])
            #expect(translator.calls.map(\.texts) == [[Self.secondSent]])
            let translation = try #require(project.document.captions.translation)
            #expect(translation.from == "es-MX" && translation.language == "en")
            #expect(
                translation.segments == [
                    TranslatedSegment(take: "take-001", start: words[0].start, end: words[5].end, text: "One two three four five six.", by: .script),
                    TranslatedSegment(
                        take: "take-001", start: words[6].start, end: words[11].end, text: "Seven eight nine ten eleven twelve.", by: .script),
                    TranslatedSegment(take: "take-001", start: words[12].start, end: words[19].end, text: "[en] " + Self.secondSent, by: .device),
                ])
            #expect(DocumentRules.problems(in: project.document).isEmpty)

            // The report says it.
            let report = await project.report()
            #expect(
                report.captions == CaptionsReport(translation: TranslationReport(language: "en", from: "es-MX", segments: 3, script: 2)))
            await project.close()
        }
    }

    /// Puntos a vigilar 4: in script mode, a pair this Mac does not have leaves what is said outside the script without
    /// captions, with a warning, and the script's captions are put; a script that covers everything never asks the
    /// translator, so it needs none.
    @Test func aScriptNeedsTheMacOnlyForWhatItDoesNotSay() async throws {
        try await withTemporaryDirectory { dir in
            var environment = APIFixtures.environment(in: dir)
            let downloadable = FakeCaptionTranslator(status: .downloadable)
            environment.translator = downloadable
            let url = try await APIFixtures.transcribed(in: dir, environment: environment)
            let project = try await TomaProject.open(url, mode: .edit, environment: environment)
            let first = [ScriptCaption(said: Self.first, caption: "One to twelve.")]
            let result = try await project.apply(.translateCaptions(language: "en", script: first))
            #expect(result.changed)
            #expect(
                result.warnings == [
                    "7 words outside the script have no captions: the translation from es-MX to en is not on this Mac: download it in "
                        + "System Settings ▸ General ▸ Language & Region ▸ Translation Languages"
                ])
            #expect(project.document.captions.translation?.segments.map(\.text) == ["One to twelve."])
            #expect(downloadable.calls.isEmpty)
            await project.close()

            // No translator at all: a script that covers everything said needs none.
            environment.translator = nil
            let again = try await TomaProject.open(url, mode: .edit, environment: environment)
            let whole = [ScriptCaption(said: Self.first, caption: "One to twelve."), ScriptCaption(said: Self.second, caption: "And the rest.")]
            let covered = try await again.apply(.translateCaptions(language: "en", script: whole))
            #expect(covered.changed && covered.warnings == nil)
            #expect(again.document.captions.translation?.segments.map(\.by) == [.script, .script])
            // Nothing of it heard, and what is said needs this Mac, which cannot: that is why no caption would come of it.
            let unheard = await APIFixtures.apiError {
                _ = try await again.apply(.translateCaptions(language: "en", script: [ScriptCaption(said: "Nada de esto", caption: "None")]))
            }
            #expect(unheard?.code == .notAvailable, "\(String(describing: unheard))")
            #expect(again.document.captions.translation?.segments.map(\.by) == [.script, .script])
            await again.close()
        }
    }

    @Test func aLongCaptionIsCut() async throws {
        try await withTemporaryDirectory { dir in
            var environment = APIFixtures.environment(in: dir)
            environment.translator = FakeCaptionTranslator()
            let url = try await APIFixtures.transcribed(in: dir, environment: environment)
            let project = try await TomaProject.open(url, mode: .edit, environment: environment)
            let long = String(repeating: "Ñandú ", count: 400)
            let whole = [ScriptCaption(said: Self.first, caption: long), ScriptCaption(said: Self.second, caption: "")]
            let result = try await project.apply(.translateCaptions(language: "en", script: whole))
            #expect(result.warnings == ["the caption of paragraph 1 is longer than 2000 characters: it was cut"])
            // The second paragraph has no caption, on purpose: it is heard, so its words are not translated either.
            let segments = try #require(project.document.captions.translation?.segments)
            #expect(segments.count == 1 && segments[0].text.count <= TranslatedSegment.textLimit && segments[0].text.hasPrefix("Ñandú"))
            await project.close()
        }
    }

    /// Through the app, a list with `translateCaptions` has 5 minutes: it translates on the Mac first.
    @Test func theAppHasLongerToTranslate() {
        #expect(ProjectRunner.appTimeout(for: [.setTitle("A"), .removeCaptionTranslation]) == .seconds(30))
        #expect(ProjectRunner.appTimeout(for: [.setTitle("A"), .translateCaptions(language: "en", script: nil)]) == .seconds(300))
    }

    @Test func aScriptTooLongToAlignIsOutOfRange() async throws {
        try await withTemporaryDirectory { dir in
            let environment = APIFixtures.environment(in: dir)
            let url = try await APIFixtures.transcribed(in: dir, environment: environment)
            let project = try await TomaProject.open(url, mode: .read, environment: environment)
            // 40 001 words heard, in the first 9 s of the take, and a paragraph of 1000: more pairs than the alignment takes.
            var document = project.document
            let start = try #require(document.transcript?.takes.first?.words.first?.start)
            document.transcript?.takes[0].words = (0..<40_001).map { index in
                let at = start.adding(seconds: Double(index) * 0.0002)
                return TranscriptWord(start: at, end: at.adding(seconds: 0.0001), text: "uno")
            }
            let said = Array(repeating: "uno", count: 1000).joined(separator: " ")
            do throws(APIError) {
                _ = try await CaptionTranslationWork.translation(
                    language: "en", script: [ScriptCaption(said: said, caption: "One")], document: document,
                    timeMap: TimeMap(sequence: document.sequence), translator: FakeCaptionTranslator())
                Issue.record("it was aligned")
            } catch {
                #expect(error == APIError(.outOfRange, "translateCaptions: the script or the transcript is too long to align"))
            }
            await project.close()
        }
    }
}
