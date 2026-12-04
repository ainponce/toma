// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ProjectAPI
import ProjectFormat
import RecorderKitTestSupport
import Synchronization
import Testing
@testable import toma

/// The agent takes' tools of `toma mcp`: their schemas, the arguments they refuse, and their calls against a fake
/// control server.
extension MCPToolsTests {
    static let agentNames = [
        "script_set", "script_hold", "script_release", "take_start", "take_stop", "take_status", "take_wait", "pointer_move",
        "pointer_click",
    ]

    static let agentStatus = AgentStatus(
        phase: "recording", countdown: nil, elapsed: 4.5, project: "/tmp/Demo.toma", held: false,
        voice: AgentVoiceStatus(following: true, language: "en-US", word: 3, words: 40, lastCue: "a", nextCue: "b", problem: nil))

    @Test func agentToolsAreListedWithoutAProjectArgument() async throws {
        try await withTemporaryDirectory { dir in
            let answer = try await MCPHarness(in: dir).request("tools/list", id: .integer(1))
            let tools = try #require(answer["result"]?["tools"]?.arrayValue)
            let names = tools.compactMap { $0["name"]?.stringValue }
            // After the others, in this order.
            #expect(Array(names.suffix(Self.agentNames.count)) == Self.agentNames)
            for name in Self.agentNames {
                let tool = try #require(tools.first { $0["name"] == .string(name) })
                #expect(tool["inputSchema"]?["type"] == .string("object"), "\(name)")
                #expect(tool["inputSchema"]?["properties"]?["project"] == nil, "\(name)")
                #expect(tool["description"]?.stringValue?.isEmpty == false, "\(name)")
            }
            let wait = try #require(tools.first { $0["name"] == .string("take_wait") })
            #expect(wait["inputSchema"]?["required"] == .array([.string("cue")]))
            #expect(wait["annotations"]?["readOnlyHint"] == .bool(true))
            let start = try #require(tools.first { $0["name"] == .string("take_start") })
            #expect(start["inputSchema"]?["properties"]?["area"]?["required"]?.arrayValue?.count == 4)
            #expect(start["inputSchema"]?["properties"]?["countdown"]?["type"] == .string("boolean"))
            let move = try #require(tools.first { $0["name"] == .string("pointer_move") })
            #expect(move["inputSchema"]?["required"] == .array([.string("x"), .string("y")]))
            #expect(move["inputSchema"]?["properties"]?["ms"] != nil)
        }
    }

    @Test func agentToolsRefuseWrongArguments() async throws {
        try await withTemporaryDirectory { dir in
            let mcp = MCPHarness(in: dir)
            let bad: [(String, [String: JSONValue])] = [
                ("script_set", [:]),
                ("script_set", ["script": .string("hi"), "path": .string("a.txt")]),
                ("script_set", ["script": .string("  ")]),
                ("script_set", ["path": .string("missing.txt")]),
                ("script_set", ["script": .string("hi"), "project": .string("/x")]),
                ("script_hold", ["x": .integer(1)]),
                ("take_start", ["area": .object(["x": .integer(0), "y": .integer(0), "width": .integer(10)])]),
                ("take_start", ["area": .object(["x": .integer(0), "y": .integer(0), "width": .integer(0), "height": .integer(5)])]),
                ("take_start", ["area": .object(["x": .integer(0), "y": .integer(0), "width": .integer(9), "height": .integer(5)]), "window": .string("Notes")]),
                ("take_start", ["display": .integer(0)]),
                ("take_start", ["window": .string("")]),
                ("take_start", ["countdown": .string("no")]),
                ("take_stop", ["open_editor": .integer(1)]),
                ("take_status", ["project": .string("/x")]),
                ("take_wait", [:]),
                ("take_wait", ["cue": .string("a"), "timeout": .integer(0)]),
                ("take_wait", ["cue": .string("a"), "timeout": .integer(51)]),
                ("pointer_move", ["x": .integer(1)]),
                ("pointer_move", ["x": .integer(1), "y": .integer(1), "ms": .integer(0)]),
                ("pointer_click", ["x": .string("1"), "y": .integer(1)]),
            ]
            for (index, (tool, arguments)) in bad.enumerated() {
                let result = try await mcp.call(tool, arguments, id: Int64(index + 1))
                #expect(result["isError"] == .bool(true), "\(tool) \(arguments)")
                #expect(result["structuredContent"]?["error"]?["code"] == .string("invalidCommand"), "\(tool) \(arguments)")
            }
        }
    }

    @Test func agentToolsWithoutAnAppAreNotAvailable() async throws {
        try await withTemporaryDirectory { dir in
            let result = try await MCPHarness(in: dir).call("take_status", [:], id: 1)
            #expect(result["isError"] == .bool(true))
            #expect(result["structuredContent"]?["error"]?["code"] == .string("notAvailable"))
        }
    }

    @Test func agentToolsSendWhatTheyAreGiven() async throws {
        try await withFakeApp(handler: { request in
            switch request.op {
            case .scriptSet: .agent(warning: "No English model.")
            case .takeStart: .agent(status: Self.agentStatus)
            case .takeStop: .agent(project: "/tmp/Demo.toma")
            default: .done
            }
        }) { context, requests in
            let script = try await ScriptSetTool().call(
                .object(["script": .string("Hi [[a]] there"), "language": .string("en-US")]), context: context)
            #expect(script.structured == .object(["ok": .bool(true), "warning": .string("No English model.")]))
            _ = try await TakeStartTool().call(
                .object(["window": .string("Notes/Doc"), "countdown": .bool(false)]), context: context)
            _ = try await PointerMoveTool().call(.object(["x": .integer(10), "y": .number(20.5), "ms": .integer(400)]), context: context)
            _ = try await PointerClickTool().call(.object(["x": .integer(1), "y": .integer(2)]), context: context)
            let seen = requests.all
            #expect(seen.map(\.op) == [.scriptSet, .takeStart, .pointerMove, .pointerClick])
            #expect(seen[0].script == "Hi [[a]] there")
            #expect(seen[0].language == "en-US")
            #expect(seen[1].source == TakeSource(window: "Notes/Doc"))
            #expect(seen[1].countdown == false)
            #expect(seen[2].point == ControlPoint(x: 10, y: 20.5))
            #expect(seen[2].durationMs == 400)
            #expect(seen[3].point == ControlPoint(x: 1, y: 2))
        }
    }

    @Test func takeStopGivesTheProject() async throws {
        try await withFakeApp(handler: { request in
            request.op == .takeStop ? .agent(project: "/tmp/Demo.toma") : .done
        }) { context, requests in
            let result = try await TakeStopTool().call(.object(["open_editor": .bool(true)]), context: context)
            #expect(result.isError == false)
            #expect(result.structured == .object(["project": .string("/tmp/Demo.toma")]))
            #expect(requests.all.first?.openEditor == true)
        }
    }

    @Test func takeWaitTimingOutIsNotAnError() async throws {
        try await withFakeApp(handler: { request in
            switch request.op {
            case .takeWait: .refused(APIError(.refused, "Timed out waiting for [[\(request.cue ?? "")]]."))
            default: .agent(status: Self.agentStatus)
            }
        }) { context, requests in
            let result = try await TakeWaitTool().call(.object(["cue": .string("b"), "timeout": .integer(2)]), context: context)
            #expect(result.isError == false)
            #expect(result.structured["reached"] == .bool(false))
            #expect(result.structured["status"]?["phase"] == .string("recording"))
            #expect(result.structured["status"]?["voice"]?["nextCue"] == .string("b"))
            let seen = requests.all
            #expect(seen.map(\.op) == [.takeWait, .takeStatus])
            #expect(seen[0].cue == "b")
            #expect(seen[0].timeout == 2)
        }
    }

    @Test func takeWaitReachedAndOtherErrors() async throws {
        try await withFakeApp(handler: { request in
            switch (request.op, request.cue) {
            case (.takeWait, "nope"?): .refused(APIError(.invalidCommand, "The script has no cue “nope”."))
            case (.takeWait, _): .agent()
            default: .agent(status: Self.agentStatus)
            }
        }) { context, _ in
            let reached = try await TakeWaitTool().call(.object(["cue": .string("a")]), context: context)
            #expect(reached.structured["reached"] == .bool(true))
            #expect(reached.structured["status"]?["voice"]?["lastCue"] == .string("a"))
            await #expect(throws: APIError(.invalidCommand, "The script has no cue “nope”.")) {
                try await TakeWaitTool().call(.object(["cue": .string("nope")]), context: context)
            }
        }
    }

    /// `body` with the context of a server that answers with `handler`, at a short path, and the requests it got.
    private func withFakeApp(
        handler: @escaping @Sendable (ControlRequest) -> ControlResponse,
        _ body: (MCPContext, Requests) async throws -> Void
    ) async throws {
        var template = Array("/tmp/toma-XXXXXX".utf8CString)
        guard let made = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress!) }) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let short = URL(fileURLWithPath: String(cString: made), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: short) }
        var environment = CLIFixtures.environment(in: short)
        environment.controlSocket = short.appending(path: "c.sock")
        let requests = Requests()
        let server = ControlServer(path: environment.controlSocket) { request in
            requests.append(request)
            return handler(request)
        }
        try server.start()
        defer { server.stop() }
        try await body(MCPContext(environment: environment, workingDirectory: short, progress: nil), requests)
    }
}

/// The requests a fake app got.
private final class Requests: Sendable {
    private let seen = Mutex<[ControlRequest]>([])
    var all: [ControlRequest] { seen.withLock { $0 } }
    func append(_ request: ControlRequest) { seen.withLock { $0.append(request) } }
}
