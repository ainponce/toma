// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ProjectAPI
import RecorderKitTestSupport
import Synchronization
import Testing

/// `toma script`, `toma take` and `toma pointer` (tomas dirigidas, T6): what each sends to the app, what it prints and how
/// it fails, against a fake app on a control socket of a short path. Parsing never reaches the socket.
@Suite struct AgentCommandsTests {
    private static let voice = AgentVoiceStatus(
        following: true, language: "en-US", word: 4, words: 20, lastCue: "intro", nextCue: "end", problem: nil)
    private static let status = AgentStatus(
        phase: "recording", countdown: nil, elapsed: 12.5, project: "/tmp/A.toma", held: false, voice: voice)

    /// What the fake app saw and what it answers with.
    private final class FakeApp: Sendable {
        private let requests = Mutex<[ControlRequest]>([])
        let reply: @Sendable (ControlRequest) -> ControlResponse
        init(reply: @escaping @Sendable (ControlRequest) -> ControlResponse) { self.reply = reply }
        var seen: [ControlRequest] { requests.withLock { $0 } }
        func note(_ request: ControlRequest) { requests.withLock { $0.append(request) } }
    }

    /// Runs `arguments` against a fake app that answers with `reply`, and gives the run and what the app was asked.
    private func drive(
        _ arguments: [String], input: Data? = nil, reply: @escaping @Sendable (ControlRequest) -> ControlResponse = { _ in .done }
    ) async throws -> (CLIFixtures.Run, [ControlRequest]) {
        try await withTemporaryDirectory { dir in
            try await withShortDirectory { short in
                let path = short.appending(path: "control.sock")
                let app = FakeApp(reply: reply)
                let server = ControlServer(path: path) { request in
                    app.note(request)
                    return app.reply(request)
                }
                try server.start()
                defer { server.stop() }
                let run = try await CLIFixtures.toma(
                    arguments, in: dir, input: input, extra: ["TOMA_CONTROL_SOCKET": path.path])
                return (run, app.seen)
            }
        }
    }

    // MARK: - script

    @Test func scriptSetSendsTheScriptAndDetectsTheLanguage() async throws {
        let text = "Hello everyone, today we are going to look at how the new recorder works. [[intro]] It is quick and simple. [[end]]"
        let (run, seen) = try await drive(["script", "set", "-"], input: Data(text.utf8))
        #expect(run.status == 0, "\(run.stderr)")
        #expect(run.stdout.isEmpty)
        #expect(seen.count == 1)
        #expect(seen.first?.op == .scriptSet)
        #expect(seen.first?.script == text)
        #expect(seen.first?.language == "en")
    }

    @Test func scriptSetReadsAFileAndTakesALanguage() async throws {
        try await withTemporaryDirectory { dir in
            try Data("Hola a todos [[a]] y gracias.".utf8).write(to: dir.appending(path: "guion.txt"))
            try await withShortDirectory { short in
                let path = short.appending(path: "control.sock")
                let seen = Mutex<[ControlRequest]>([])
                let server = ControlServer(path: path) { request in
                    seen.withLock { $0.append(request) }
                    return ControlResponse(
                        handled: true, results: [], error: nil, failedIndex: nil, warning: "missing model for fr")
                }
                try server.start()
                defer { server.stop() }
                let run = try await CLIFixtures.toma(
                    ["script", "set", "guion.txt", "--language", "fr", "--json"], in: dir, extra: ["TOMA_CONTROL_SOCKET": path.path])
                #expect(run.status == 0, "\(run.stderr)")
                #expect(seen.withLock { $0 }.first?.language == "fr")
                #expect(seen.withLock { $0 }.first?.script == "Hola a todos [[a]] y gracias.")
                #expect(run.stderr.contains("warning: missing model for fr"))
                let object = try run.object()
                #expect(object["done"] as? Bool == true)
                #expect(object["warning"] as? String == "missing model for fr")
            }
        }
    }

    @Test func scriptSetLeavesTheLanguageOutWhenItIsNotClear() async throws {
        let (run, seen) = try await drive(["script", "set", "-"], input: Data("[[a]] ok [[b]]".utf8))
        #expect(run.status == 0, "\(run.stderr)")
        #expect(seen.first?.language == nil)
    }

    @Test func scriptSetWithAnEmptyScriptOrFileFails() async throws {
        let (empty, seen) = try await drive(["script", "set", "-"], input: Data("  [[a]] \n".utf8))
        #expect(empty.status == 2)
        #expect(seen.isEmpty)
        let (missing, _) = try await drive(["script", "set", "nope.txt", "--json"])
        #expect(missing.status == 2)
        #expect(missing.errorCode == "invalidCommand")
    }

    @Test func holdAndRelease() async throws {
        let (hold, seenHold) = try await drive(["script", "hold"])
        #expect(hold.status == 0)
        #expect(seenHold.map(\.op) == [.scriptHold])
        let (release, seenRelease) = try await drive(["script", "release", "--json"])
        #expect(release.status == 0)
        #expect(seenRelease.map(\.op) == [.scriptRelease])
        #expect(try release.object()["done"] as? Bool == true)
    }

    // MARK: - take

    @Test func takeStartWithAnArea() async throws {
        let (run, seen) = try await drive(["take", "start", "--area", "10,20,800.5,600", "--no-countdown"]) { _ in
            ControlResponse(handled: true, results: [], error: nil, failedIndex: nil, status: Self.status)
        }
        #expect(run.status == 0, "\(run.stderr)")
        #expect(seen.first?.op == .takeStart)
        #expect(seen.first?.source == TakeSource(area: ControlRect(x: 10, y: 20, width: 800.5, height: 600)))
        #expect(seen.first?.countdown == false)
    }

    @Test func takeStartWithoutOptionsRecordsTheMainDisplay() async throws {
        let (run, seen) = try await drive(["take", "start"])
        #expect(run.status == 0)
        #expect(seen.first?.source == nil)
        #expect(seen.first?.countdown == nil)
        let (display, seenDisplay) = try await drive(["take", "start", "--display", "2", "--area", "0,0,100,100"])
        #expect(display.status == 0)
        #expect(seenDisplay.first?.source == TakeSource(area: ControlRect(x: 0, y: 0, width: 100, height: 100), display: 2))
        let (window, seenWindow) = try await drive(["take", "start", "--window", "Safari/Docs"])
        #expect(window.status == 0)
        #expect(seenWindow.first?.source == TakeSource(window: "Safari/Docs"))
    }

    @Test func malformedOptionsAreUsageErrors() async throws {
        for arguments in [
            ["take", "start", "--area", "1,2,3"], ["take", "start", "--area", "a,b,c,d"], ["take", "start", "--area", "1,2,0,5"],
            ["take", "start", "--area", "1,2,3,4", "--window", "Safari"], ["take", "wait", "--cue", "a", "--timeout", "0"],
            ["pointer", "move", "x", "1"],
        ] {
            let (run, seen) = try await drive(arguments)
            #expect(run.status == 2, "\(arguments): \(run.stderr)")
            #expect(seen.isEmpty)
        }
        let (json, _) = try await drive(["take", "start", "--area", "1,2,3", "--json"])
        #expect(json.status == 2)
        #expect(json.errorCode == "invalidCommand")
    }

    @Test func takeStopPrintsOnlyThePath() async throws {
        let answer: @Sendable (ControlRequest) -> ControlResponse = { _ in
            ControlResponse(handled: true, results: [], error: nil, failedIndex: nil, project: "/tmp/Take 1.toma")
        }
        let (run, seen) = try await drive(["take", "stop"], reply: answer)
        #expect(run.status == 0, "\(run.stderr)")
        #expect(run.stdout == "/tmp/Take 1.toma\n")
        #expect(seen.first?.op == .takeStop)
        #expect(seen.first?.openEditor == nil)
        let (json, seenJSON) = try await drive(["take", "stop", "--open-editor", "--json"], reply: answer)
        #expect(try json.object()["project"] as? String == "/tmp/Take 1.toma")
        #expect(seenJSON.first?.openEditor == true)
    }

    @Test func takeStatusInTextAndJSON() async throws {
        let answer: @Sendable (ControlRequest) -> ControlResponse = { _ in
            ControlResponse(handled: true, results: [], error: nil, failedIndex: nil, status: Self.status)
        }
        let (text, _) = try await drive(["take", "status"], reply: answer)
        #expect(text.status == 0, "\(text.stderr)")
        #expect(text.stdout.contains("phase: recording\n"))
        #expect(text.stdout.contains("elapsed: 12.5\n"))
        #expect(text.stdout.contains("project: /tmp/A.toma\n"))
        #expect(text.stdout.contains("held: false\n"))
        #expect(text.stdout.contains("last cue: intro\n"))
        let (json, _) = try await drive(["take", "status", "--json"], reply: answer)
        let decoded = try JSONDecoder().decode(AgentStatus.self, from: Data(json.stdout.utf8))
        #expect(decoded == Self.status)
        #expect(try json.object()["countdown"] is NSNull)
    }

    @Test func takeWaitSendsTheCueAndTheTimeout() async throws {
        let (run, seen) = try await drive(["take", "wait", "--cue", "intro", "--timeout", "12"])
        #expect(run.status == 0, "\(run.stderr)")
        #expect(seen.first?.op == .takeWait)
        #expect(seen.first?.cue == "intro")
        #expect(seen.first?.timeout == 12)
        let (byDefault, seenDefault) = try await drive(["take", "wait", "--cue", "end"])
        #expect(byDefault.status == 0)
        #expect(seenDefault.first?.timeout == 180)
    }

    @Test func takeWaitTimingOutExitsWithOneAndTheReason() async throws {
        let (run, _) = try await drive(["take", "wait", "--cue", "x", "--timeout", "1"]) { _ in
            .refused(APIError(.refused, "the voice did not reach the cue x in 1 s"))
        }
        #expect(run.status == 1)
        #expect(run.stdout.isEmpty)
        #expect(run.stderr.contains("the voice did not reach the cue x"))
        let (json, _) = try await drive(["take", "wait", "--cue", "x", "--json"]) { _ in
            .refused(APIError(.refused, "late"))
        }
        #expect(json.status == 1)
        #expect(json.errorCode == "refused")
    }

    // MARK: - pointer

    @Test func pointerMoveAndClick() async throws {
        let (move, seenMove) = try await drive(["pointer", "move", "100", "200.5", "--ms", "400"])
        #expect(move.status == 0, "\(move.stderr)")
        #expect(seenMove.first?.op == .pointerMove)
        #expect(seenMove.first?.point == ControlPoint(x: 100, y: 200.5))
        #expect(seenMove.first?.durationMs == 400)
        let (plain, seenPlain) = try await drive(["pointer", "move", "1", "2"])
        #expect(plain.status == 0)
        #expect(seenPlain.first?.durationMs == nil)
        let (click, seenClick) = try await drive(["pointer", "click", "5", "6", "--json"])
        #expect(click.status == 0)
        #expect(seenClick.first?.op == .pointerClick)
        #expect(seenClick.first?.point == ControlPoint(x: 5, y: 6))
        #expect(try click.object()["done"] as? Bool == true)
    }

    // MARK: - Errors

    @Test func withoutTheAppItIsNotAvailable() async throws {
        try await withTemporaryDirectory { dir in
            try await withShortDirectory { short in
                let extra = ["TOMA_CONTROL_SOCKET": short.appending(path: "none.sock").path]
                let run = try await CLIFixtures.toma(["take", "status", "--json"], in: dir, extra: extra)
                #expect(run.status == 1)
                #expect(run.errorCode == "notAvailable")
                let text = try await CLIFixtures.toma(["pointer", "click", "1", "1"], in: dir, extra: extra)
                #expect(text.status == 1)
                #expect(text.stderr.contains("Toma isn't open"))
            }
        }
    }

    @Test func anOldAppSaysToUpdate() async throws {
        let (run, _) = try await drive(["take", "status", "--json"]) { _ in
            .refused(APIError(.invalidCommand, "the request is not one of the control socket's messages"))
        }
        #expect(run.status == 1)
        #expect(run.errorCode == "notAvailable")
        #expect(run.stderr.isEmpty)
        let (text, _) = try await drive(["script", "hold"]) { _ in
            .refused(APIError(.invalidCommand, "the request is not one of the control socket's messages"))
        }
        #expect(text.stderr.contains("Update Toma"))
    }
}
