// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import Testing
@testable import ProjectAPI

/// The agent takes' messages (tomas dirigidas, T2): each op goes over the wire with its fields and comes back as it was,
/// in version 1 of the messages; what an older `toma` sends and an older app answers reads as it did; and `AgentControl`
/// says each failure as the API's error, with what to do. Over the socket: `ControlSocketTests`.
@Suite struct AgentMessagesTests {
    static let status = AgentStatus(
        phase: "recording", countdown: nil, elapsed: 12.5, project: "/Users/someone/Movies/Toma/Demo.toma", held: true,
        voice: AgentVoiceStatus(
            following: true, language: "en-US", word: 42, words: 120, lastCue: "01-intro", nextCue: "rep", problem: nil))

    /// Every agent op, some more than once, with the fields it takes.
    static let agentRequests: [ControlRequest] = [
        ControlRequest(op: .scriptSet, script: "[[01-intro]] We sell… [[rep]]GDPR says… [[end]]", language: "en-US"),
        ControlRequest(op: .scriptSet, script: "Hola, ¿qué tal?\n[[fin]]"),
        ControlRequest(op: .scriptHold),
        ControlRequest(op: .scriptRelease),
        ControlRequest(
            op: .takeStart, source: TakeSource(area: ControlRect(x: 10, y: 20.5, width: 800, height: 600), display: 2),
            countdown: false),
        ControlRequest(op: .takeStart, source: TakeSource(window: "Safari/Dilicheckrep"), countdown: true),
        ControlRequest(op: .takeStart, source: TakeSource(window: "4711")),
        ControlRequest(op: .takeStart),
        ControlRequest(op: .takeStop, openEditor: true),
        ControlRequest(op: .takeStop),
        ControlRequest(op: .takeStatus),
        ControlRequest(op: .takeWait, cue: "rep", timeout: 45),
        ControlRequest(op: .pointerMove, point: ControlPoint(x: 640, y: 400.5), durationMs: 700),
        ControlRequest(op: .pointerMove, point: ControlPoint(x: -20, y: 0)),
        ControlRequest(op: .pointerClick, point: ControlPoint(x: 12, y: 34)),
    ]

    @Test func eachAgentOpGoesAndComesBackWithItsFields() throws {
        for request in Self.agentRequests {
            let line = try ControlWire.line(request)
            #expect(line.last == 0x0A)
            #expect(!line.dropLast().contains(0x0A), "one line")
            let back = try ControlWire.decode(ControlRequest.self, from: line.dropLast())
            #expect(back == request)
            #expect(back.version == ControlRequest.currentVersion)
        }
        // Each op by its case's name.
        #expect(Set(Self.agentRequests.map(\.op.rawValue)) == [
            "scriptSet", "scriptHold", "scriptRelease", "takeStart", "takeStop", "takeStatus", "takeWait", "pointerMove",
            "pointerClick",
        ])
        // The keys as they go, sorted, in version 1; a field not given is not there.
        #expect(try text(ControlRequest(op: .takeWait, cue: "rep", timeout: 45)) == #"{"cue":"rep","op":"takeWait","timeout":45,"version":1}"#)
        #expect(try text(ControlRequest(op: .pointerMove, point: ControlPoint(x: 640, y: 400.5), durationMs: 700))
            == #"{"durationMs":700,"op":"pointerMove","point":{"x":640,"y":400.5},"version":1}"#)
        #expect(try text(Self.agentRequests[4])
            == #"{"countdown":false,"op":"takeStart","source":{"area":{"height":600,"width":800,"x":10,"y":20.5},"display":2},"version":1}"#)
        #expect(try text(ControlRequest(op: .takeStop, openEditor: true)) == #"{"op":"takeStop","openEditor":true,"version":1}"#)
        #expect(try text(ControlRequest(op: .scriptSet, script: "a [[b]]", language: "es"))
            == #"{"language":"es","op":"scriptSet","script":"a [[b]]","version":1}"#)
    }

    /// What an older `toma` sends reads as it did, and the requests of the editor's ops go as they went: none of the new
    /// keys.
    @Test func anOldRequestReadsAndGoesAsItDid() throws {
        let ping = ControlRequest(op: .ping, package: nil, commands: nil)
        #expect(try text(ping) == #"{"op":"ping","version":1}"#)
        #expect(try text(ControlRequest(op: .flush, package: "/tmp/Demo.toma", commands: nil))
            == #"{"op":"flush","package":"/tmp/Demo.toma","version":1}"#)
        let apply = ControlRequest(op: .apply, package: "/tmp/Demo.toma", commands: [.addMarker(at: 1.5, name: "CLI"), .setTitle("Demo")])
        let keys = try #require(try JSONSerialization.jsonObject(with: ControlWire.line(apply)) as? [String: Any])
        #expect(Set(keys.keys) == ["commands", "op", "package", "version"])
        // The old initializer and the new one give the same request.
        #expect(apply == ControlRequest(op: .apply, package: "/tmp/Demo.toma", commands: apply.commands, script: nil))

        // As an older `toma` wrote them, without a version too.
        let undo = try ControlWire.decode(ControlRequest.self, from: Data(#"{"op":"undo","package":"/tmp/Demo.toma"}"#.utf8))
        #expect(undo == ControlRequest(op: .undo, package: "/tmp/Demo.toma", commands: nil))
        #expect(undo.version == 1)
        let old = try ControlWire.decode(ControlRequest.self, from: ControlWire.line(apply).dropLast())
        #expect(old == apply)
        #expect([old.script, old.language, old.cue].allSatisfy { $0 == nil })
        #expect(old.source == nil && old.countdown == nil && old.openEditor == nil && old.timeout == nil)
        #expect(old.point == nil && old.durationMs == nil)
    }

    /// The answers of the editor's ops go as they went, and an older app's read as they did; an agent op's carries what
    /// it asks for.
    @Test func answersOldAndNew() throws {
        #expect(try text(ControlResponse.done) == #"{"handled":true,"results":[]}"#)
        #expect(try text(ControlResponse.notHandled) == #"{"handled":false,"results":[]}"#)
        #expect(try text(ControlResponse.refused(APIError(.locked, "x")))
            == #"{"error":{"code":"locked","message":"x"},"handled":true,"results":[]}"#)
        let old = try ControlWire.decode(
            ControlResponse.self, from: Data(#"{"error":{"code":"refused","message":"no"},"failedIndex":1,"handled":true,"results":[]}"#.utf8))
        #expect(old == ControlResponse(handled: true, results: [], error: APIError(.refused, "no"), failedIndex: 1))
        #expect(old.status == nil && old.project == nil && old.warning == nil)

        let answers: [ControlResponse] = [
            .agent(),
            .agent(status: Self.status),
            .agent(project: "/Users/someone/Movies/Toma/Demo.toma"),
            .agent(warning: "There is no speech model for en-US on this Mac."),
            // A wait that timed out: refused, with where the voice is.
            ControlResponse(
                handled: true, results: [], error: APIError(.refused, "Timed out waiting for [[rep]]."), failedIndex: nil,
                status: Self.status),
        ]
        for answer in answers {
            let back = try ControlWire.decode(ControlResponse.self, from: ControlWire.line(answer).dropLast())
            #expect(back == answer)
        }
        #expect(ControlResponse.agent() == .done)
        #expect(try text(ControlResponse.agent(project: "/p.toma")) == #"{"handled":true,"project":"/p.toma","results":[]}"#)
    }

    /// `take status --json`'s document: every key, a missing value as `null`; and one without them reads too.
    @Test func statusHasEveryKey() throws {
        var status = Self.status
        status.voice = AgentVoiceStatus(
            following: false, language: nil, word: 0, words: 0, lastCue: nil, nextCue: nil, problem: "missingLanguage:en-US")
        let object = try #require(try JSONSerialization.jsonObject(with: ControlWire.line(status)) as? [String: Any])
        #expect(Set(object.keys) == ["phase", "countdown", "elapsed", "project", "held", "voice"])
        #expect(object["countdown"] is NSNull)
        let voice = try #require(object["voice"] as? [String: Any])
        #expect(Set(voice.keys) == ["following", "language", "word", "words", "lastCue", "nextCue", "problem"])
        #expect(voice["language"] is NSNull && voice["lastCue"] is NSNull && voice["nextCue"] is NSNull)
        #expect(voice["problem"] as? String == "missingLanguage:en-US")
        #expect(try ControlWire.decode(AgentStatus.self, from: ControlWire.line(status).dropLast()) == status)
        #expect(try text(AgentVoiceStatus(following: true, language: "es", word: 3, words: 9, lastCue: "a", nextCue: nil, problem: nil))
            == #"{"following":true,"language":"es","lastCue":"a","nextCue":null,"problem":null,"word":3,"words":9}"#)

        let sparse = #"{"held":false,"phase":"idle","voice":{"following":false,"word":0,"words":0}}"#
        let read = try ControlWire.decode(AgentStatus.self, from: Data(sparse.utf8))
        #expect(read == AgentStatus(
            phase: "idle", countdown: nil, elapsed: nil, project: nil, held: false,
            voice: AgentVoiceStatus(following: false, language: nil, word: 0, words: 0, lastCue: nil, nextCue: nil, problem: nil)))
    }

    @Test func onlyTheAgentOpsNeedTheApp() {
        for op in [ControlRequest.Op.ping, .apply, .undo, .redo, .flush] {
            #expect(!op.needsTheApp, "\(op)")
        }
        for op in Self.agentRequests.map(\.op) {
            #expect(op.needsTheApp, "\(op)")
        }
    }

    /// Each failure of the connection as the API's error, with what to do.
    @Test func connectionFailuresSayWhatToDo() {
        let notOpen = APIError(.notAvailable, "Toma isn't open. Open Toma and try again.")
        for error in [ControlSocketError.noServer, .pathTooLong, .notASocket] {
            #expect(AgentControl.apiError(error) == notOpen)
        }
        #expect(AgentControl.apiError(.timedOut) == APIError(.refused, "Toma didn't answer in time."))
        let system = AgentControl.apiError(.system(ECONNRESET))
        #expect(system.code == .refused)
        #expect(system.message.contains("errno \(ECONNRESET)"))
        #expect(system.message.contains(String(cString: strerror(ECONNRESET))))
        #expect(AgentControl.apiError(.inUse).code == .refused)
    }

    /// An answer's error: an app that cannot read the op is one too old; any other goes as it came.
    @Test func answerErrorsAreThrownOrSaidAsTooOld() throws {
        // What `ControlServer` answers a request it cannot read, as an older app does to a new op.
        let old = ControlResponse.refused(APIError(.invalidCommand, "the request is not one of Toma's control socket"))
        #expect(throws: APIError(.notAvailable, "This Toma doesn't have agent takes. Update Toma.")) {
            try AgentControl.checked(old)
        }
        for error in [
            APIError(.invalidCommand, "this needs Toma's agent takes"), APIError(.refused, "A take is already running."),
            APIError(.notAvailable, "Toma needs Accessibility to move the pointer."),
        ] {
            #expect(throws: error) { try AgentControl.checked(.refused(error)) }
        }
        let timedOut = ControlResponse(
            handled: true, results: [], error: APIError(.refused, "Timed out waiting for [[rep]]."), failedIndex: nil,
            status: Self.status)
        #expect(throws: APIError(.refused, "Timed out waiting for [[rep]].")) { try AgentControl.checked(timedOut) }
        let fine = ControlResponse.agent(status: Self.status)
        #expect(try AgentControl.checked(fine) == fine)
    }
}

/// `value` as it goes over the wire, without its `\n`.
private func text(_ value: some Encodable) throws -> String {
    String(decoding: try ControlWire.line(value).dropLast(), as: UTF8.self)
}
