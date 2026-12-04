// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ProjectAPI
import ProjectFormat

// The agent takes' tools (tomas dirigidas): an agent drives the running app over its control socket. None takes a
// `project` argument (the take has no package yet), so none is serialized with the edits.

/// What the agent tools share: the request to the app, and the arguments they read.
enum AgentTools {
    /// How long the app has to answer what answers at once.
    static let quick: Duration = .seconds(10)
    /// The longest `take_wait` waits for the cue, in seconds: Claude Desktop cuts a call at 60 s.
    static let maxWait = 50.0
    static let defaultWait = 30.0

    /// The app's answer to `request`.
    static func send(_ request: ControlRequest, context: MCPContext, timeout: Duration) async throws -> ControlResponse {
        try await AgentControl.send(request, environment: context.environment, timeout: timeout)
    }

    /// The status the app answers to `takeStatus`.
    static func status(context: MCPContext) async throws -> AgentStatus {
        let response = try await send(ControlRequest(op: .takeStatus), context: context, timeout: quick)
        guard let status = response.status else { throw APIError(.refused, "Toma didn't say where the take is.") }
        return status
    }

    /// A required finite number.
    static func number(_ arguments: MCPArguments, _ key: String) throws(APIError) -> Double {
        guard let value = try arguments.optionalNumber(key) else {
            throw APIError(.invalidCommand, "\(arguments.tool) needs the argument “\(key)”")
        }
        return value
    }

    static func area(_ value: JSONValue?, tool: String) throws(APIError) -> ControlRect? {
        guard let value else { return nil }
        let keys: Set<String> = ["x", "y", "width", "height"]
        guard case let .object(members) = value else { throw APIError(.invalidCommand, "\(tool): “area” is {x, y, width, height}") }
        if let unknown = members.keys.sorted().first(where: { !keys.contains($0) }) {
            throw APIError(.invalidCommand, "\(tool): “area” has no member “\(unknown)”; it takes x, y, width and height")
        }
        func member(_ key: String) throws(APIError) -> Double {
            let number: Double? =
                switch members[key] {
                case let .integer(value)?: Double(value)
                case let .unsigned(value)?: Double(value)
                case let .number(value)?: value
                default: nil
                }
            guard let number, number.isFinite else { throw APIError(.invalidCommand, "\(tool): “area.\(key)” is a number") }
            return number
        }
        let rect = ControlRect(x: try member("x"), y: try member("y"), width: try member("width"), height: try member("height"))
        guard rect.width > 0, rect.height > 0 else { throw APIError(.invalidCommand, "\(tool): the area has no size") }
        return rect
    }

    static let pointDescription = "Points from the top left of the main display."
}

/// `script_set{script | path, language}`: `scriptSet`.
struct ScriptSetTool: MCPTool {
    let name = "script_set"
    let description = """
        Loads a script into Toma's teleprompter and turns the teleprompter and “Follow the voice” on. Give the text \
        (script) or a file that holds it (path). Cues are marks [[name]] (letters, digits, . _ -; each name once) \
        in the text: they are not shown, and each is a point in the word after it that take_wait can wait for; [[end]] \
        fires when the last word is said. The voice follows in the script's language (language, like en-US; by \
        default the one of Captions): an English script needs macOS 26 and an English speech model on this Mac. \
        Answers at once; warning says when that model is missing.
        """
    var inputSchema: JSONValue {
        MCPSchema.object([
            "script": MCPSchema.string("The script, with its cues [[name]]. Give this or path."),
            "path": MCPSchema.string("A text file with the script, absolute or from the server's working directory."),
            "language": MCPSchema.string("The voice's language, like en-US or es-MX. Default: the one of Captions."),
        ])
    }
    var annotations: JSONValue? { MCPSchema.annotations("Set Toma's teleprompter script", readOnly: false) }

    func call(_ arguments: JSONValue, context: MCPContext) async throws -> MCPToolResult {
        let arguments = try MCPArguments(arguments, tool: name, keys: ["script", "path", "language"])
        let given = try arguments.optionalString("script"), path = try arguments.optionalString("path")
        let language = try arguments.optionalString("language")
        if language?.isEmpty == true { throw APIError(.invalidCommand, "script_set: “language” is empty") }
        let script: String
        switch (given, path) {
        case (nil, nil): throw APIError(.invalidCommand, "script_set needs “script” or “path”")
        case (.some, .some): throw APIError(.invalidCommand, "script_set takes “script” or “path”, not both")
        case let (text?, nil): script = text
        case let (nil, file?):
            let url = URL(filePath: (file as NSString).expandingTildeInPath, relativeTo: context.workingDirectory)
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
                throw APIError(.invalidCommand, "script_set: can't read the text file at “\(file)”")
            }
            script = text
        }
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError(.invalidCommand, "script_set: the script is empty")
        }
        let response = try await AgentTools.send(
            ControlRequest(op: .scriptSet, script: script, language: language), context: context, timeout: AgentTools.quick)
        var result: [String: JSONValue] = ["ok": .bool(true)]
        if let warning = response.warning { result["warning"] = .string(warning) }
        return MCPToolResult(structured: .object(result), isError: false)
    }
}

/// `script_hold`, `script_release`: the teleprompter's hold.
struct ScriptHoldTool: MCPTool {
    let name = "script_hold"
    let description = """
        Holds the teleprompter: it shows “Hold on…” and does not go past the line it is on, while the voice keeps \
        listening. Release it with script_release; it lets go by itself when the take ends or after 60 seconds. \
        Answers at once.
        """
    var inputSchema: JSONValue { MCPSchema.object([:]) }
    var annotations: JSONValue? { MCPSchema.annotations("Hold Toma's teleprompter", readOnly: false) }

    func call(_ arguments: JSONValue, context: MCPContext) async throws -> MCPToolResult {
        _ = try MCPArguments(arguments, tool: name, keys: [])
        _ = try await AgentTools.send(ControlRequest(op: .scriptHold), context: context, timeout: AgentTools.quick)
        return MCPToolResult(structured: .object(["ok": .bool(true)]), isError: false)
    }
}

struct ScriptReleaseTool: MCPTool {
    let name = "script_release"
    let description = "Releases the teleprompter's hold (script_hold): it goes on with the voice. Answers at once."
    var inputSchema: JSONValue { MCPSchema.object([:]) }
    var annotations: JSONValue? { MCPSchema.annotations("Release Toma's teleprompter", readOnly: false) }

    func call(_ arguments: JSONValue, context: MCPContext) async throws -> MCPToolResult {
        _ = try MCPArguments(arguments, tool: name, keys: [])
        _ = try await AgentTools.send(ControlRequest(op: .scriptRelease), context: context, timeout: AgentTools.quick)
        return MCPToolResult(structured: .object(["ok": .bool(true)]), isError: false)
    }
}

/// `take_start{area, display, window, countdown}`: `takeStart`.
struct TakeStartTool: MCPTool {
    let name = "take_start"
    let description = """
        Starts a take in Toma, with the microphone on (the voice follows the script from script_set) and the island's \
        saved settings. Records an area (area, in points from the top left of the main display), a display (display, 1 \
        is the main one; with area, the area must be on it) or a window (window: its id, or app or app/title); with \
        none, the main display. area and window together are an error. Answers once the take is recording, after the \
        countdown (countdown: false skips it), with its status. Fails with the reason, never with a system prompt: \
        Screen Recording or the microphone missing says what to do.
        """
    var inputSchema: JSONValue {
        MCPSchema.object([
            "area": .object([
                "type": .string("object"), "description": .string("What to record. \(AgentTools.pointDescription)"),
                "properties": .object([
                    "x": MCPSchema.number("Left edge."), "y": MCPSchema.number("Top edge."),
                    "width": MCPSchema.number("Width.", minimum: 1), "height": MCPSchema.number("Height.", minimum: 1),
                ]),
                "required": .array(["x", "y", "width", "height"].map(JSONValue.string)),
            ]),
            "display": MCPSchema.integer("A display, 1 for the main one, in the order of the system's displays."),
            "window": MCPSchema.string("A window: its id, or app or app/title."),
            "countdown": MCPSchema.boolean("false starts without the countdown. Default: the app's setting."),
        ])
    }
    var annotations: JSONValue? { MCPSchema.annotations("Start a take in Toma", readOnly: false) }

    func call(_ arguments: JSONValue, context: MCPContext) async throws -> MCPToolResult {
        let arguments = try MCPArguments(arguments, tool: name, keys: ["area", "display", "window", "countdown"])
        let area = try AgentTools.area(arguments.value("area"), tool: name)
        let display = try arguments.optionalInt("display"), window = try arguments.optionalString("window")
        let countdown = try arguments.optionalBool("countdown")
        if let display, display < 1 { throw APIError(.invalidCommand, "take_start: “display” starts at 1") }
        if window?.isEmpty == true { throw APIError(.invalidCommand, "take_start: “window” is empty") }
        if area != nil, window != nil { throw APIError(.invalidCommand, "take_start: “area” and “window” can't go together") }
        if display != nil, window != nil { throw APIError(.invalidCommand, "take_start: “display” and “window” can't go together") }
        let source = (area == nil && display == nil && window == nil) ? nil : TakeSource(area: area, display: display, window: window)
        let response = try await AgentTools.send(
            ControlRequest(op: .takeStart, source: source, countdown: countdown), context: context, timeout: .seconds(90))
        let status: AgentStatus
        if let given = response.status { status = given } else { status = try await AgentTools.status(context: context) }
        return try .json(["status": status])
    }
}

/// `take_stop{open_editor}`: `takeStop`.
struct TakeStopTool: MCPTool {
    let name = "take_stop"
    let description = """
        Ends the take and gives its package: {"project": "<path>.toma"}, which the other tools take as their project \
        (add markers, transcribe, export). Without open_editor the editor does not open on it.
        """
    var inputSchema: JSONValue {
        MCPSchema.object(["open_editor": MCPSchema.boolean("true opens the editor on the take. Default: false.")])
    }
    var annotations: JSONValue? { MCPSchema.annotations("Stop the take in Toma", readOnly: false) }

    func call(_ arguments: JSONValue, context: MCPContext) async throws -> MCPToolResult {
        let arguments = try MCPArguments(arguments, tool: name, keys: ["open_editor"])
        let open = try arguments.optionalBool("open_editor")
        let response = try await AgentTools.send(
            ControlRequest(op: .takeStop, openEditor: open), context: context, timeout: .seconds(120))
        guard let project = response.project else { throw APIError(.refused, "Toma didn't say where the take went.") }
        return MCPToolResult(structured: .object(["project": .string(project)]), isError: false)
    }
}

/// `take_status`: `takeStatus`.
struct TakeStatusTool: MCPTool {
    let name = "take_status"
    let description = """
        Where the take is: phase (idle, countingDown, starting, recording or stopping), countdown, elapsed seconds, \
        project (its package), held (the teleprompter's hold) and voice: following, language, word (said) of words, \
        lastCue, nextCue and problem (null, or off, needsMacOS26, missingLanguage:<id>, noMicrophone or failed).
        """
    var inputSchema: JSONValue { MCPSchema.object([:]) }
    var annotations: JSONValue? { MCPSchema.annotations("Toma's take status", readOnly: true) }

    func call(_ arguments: JSONValue, context: MCPContext) async throws -> MCPToolResult {
        _ = try MCPArguments(arguments, tool: name, keys: [])
        return try .json(try await AgentTools.status(context: context))
    }
}

/// `take_wait{cue, timeout}`: `takeWait`.
struct TakeWaitTool: MCPTool {
    let name = "take_wait"
    let description = """
        Waits for the voice to reach the cue [[cue]] of the script, or answers at once if it passed it. Gives \
        {"reached": true, "status": …}. When timeout seconds (1 to 50, default 30) go by first it is no error: it gives \
        {"reached": false, "status": …}; call it again to go on waiting. It is an error at once if the voice does not \
        follow (the message says why) or the script has no such cue.
        """
    var inputSchema: JSONValue {
        MCPSchema.object(
            [
                "cue": MCPSchema.string("The cue's name, without the brackets. end is after the last word."),
                "timeout": MCPSchema.number("Seconds to wait, 1 to 50. Default 30.", minimum: 1),
            ], required: ["cue"])
    }
    var annotations: JSONValue? { MCPSchema.annotations("Wait for a cue in Toma", readOnly: true) }

    func call(_ arguments: JSONValue, context: MCPContext) async throws -> MCPToolResult {
        let arguments = try MCPArguments(arguments, tool: name, keys: ["cue", "timeout"])
        let cue = try arguments.string("cue")
        guard !cue.isEmpty else { throw APIError(.invalidCommand, "take_wait: “cue” is empty") }
        let timeout = try arguments.optionalNumber("timeout") ?? AgentTools.defaultWait
        guard (1...AgentTools.maxWait).contains(timeout) else {
            throw APIError(.invalidCommand, "take_wait: “timeout” is from 1 to 50 seconds")
        }
        let reached: Bool
        do {
            _ = try await AgentTools.send(
                ControlRequest(op: .takeWait, cue: cue, timeout: timeout), context: context,
                timeout: .seconds(timeout + 5))
            reached = true
        } catch let error as APIError where error.code == .refused && error.message.hasPrefix("Timed out waiting") {
            reached = false
        }
        let status = try JSONValue(encoding: try await AgentTools.status(context: context))
        return MCPToolResult(structured: .object(["reached": .bool(reached), "status": status]), isError: false)
    }
}

/// `pointer_move{x, y, ms}`: `pointerMove`.
struct PointerMoveTool: MCPTool {
    let name = "pointer_move"
    let description = """
        Moves the real pointer to (x, y), \(AgentTools.pointDescription.lowercased()) with a smooth curve that speeds \
        up and slows down, so the recording shows it as a person's. ms is how long it takes; by default it follows \
        the distance. Answers when it arrived. Needs “Let agents move the pointer” in Toma's Settings ▸ Recording and \
        Accessibility permission.
        """
    var inputSchema: JSONValue {
        MCPSchema.object(
            [
                "x": MCPSchema.number("Points from the left of the main display."),
                "y": MCPSchema.number("Points from the top of the main display."),
                "ms": MCPSchema.integer("How long the move takes, in milliseconds (1 to 30000)."),
            ], required: ["x", "y"])
    }
    var annotations: JSONValue? { MCPSchema.annotations("Move the pointer", readOnly: false) }

    func call(_ arguments: JSONValue, context: MCPContext) async throws -> MCPToolResult {
        let arguments = try MCPArguments(arguments, tool: name, keys: ["x", "y", "ms"])
        let point = ControlPoint(x: try AgentTools.number(arguments, "x"), y: try AgentTools.number(arguments, "y"))
        let ms = try arguments.optionalInt("ms")
        if let ms, !(1...30000).contains(ms) { throw APIError(.invalidCommand, "pointer_move: “ms” is from 1 to 30000") }
        _ = try await AgentTools.send(
            ControlRequest(op: .pointerMove, point: point, durationMs: ms), context: context,
            timeout: .seconds(Double(ms ?? 0) / 1000 + 10))
        return MCPToolResult(structured: .object(["ok": .bool(true)]), isError: false)
    }
}

/// `pointer_click{x, y}`: `pointerClick`.
struct PointerClickTool: MCPTool {
    let name = "pointer_click"
    let description = """
        Clicks the real pointer at (x, y), \(AgentTools.pointDescription.lowercased()) If it is not there it moves \
        first; then the button goes down and up without moving. Answers when it let go. Needs “Let agents move the \
        pointer” in Toma's Settings ▸ Recording and Accessibility permission.
        """
    var inputSchema: JSONValue {
        MCPSchema.object(
            [
                "x": MCPSchema.number("Points from the left of the main display."),
                "y": MCPSchema.number("Points from the top of the main display."),
            ], required: ["x", "y"])
    }
    var annotations: JSONValue? { MCPSchema.annotations("Click the pointer", readOnly: false) }

    func call(_ arguments: JSONValue, context: MCPContext) async throws -> MCPToolResult {
        let arguments = try MCPArguments(arguments, tool: name, keys: ["x", "y"])
        let point = ControlPoint(x: try AgentTools.number(arguments, "x"), y: try AgentTools.number(arguments, "y"))
        _ = try await AgentTools.send(ControlRequest(op: .pointerClick, point: point), context: context, timeout: .seconds(10))
        return MCPToolResult(structured: .object(["ok": .bool(true)]), isError: false)
    }
}
