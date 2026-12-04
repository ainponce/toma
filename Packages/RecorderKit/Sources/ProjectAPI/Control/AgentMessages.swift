// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation

// The agent takes' messages (tomas dirigidas): an agent drives the app over its control socket, in version 1 of its
// messages. It sets the teleprompter's script, starts and stops a take, waits for the voice to reach a cue and moves
// the pointer. None of these names a package: the app answers them, not an editor.

extension ControlRequest.Op {
    /// Whether the op is one of the agent takes' (`scriptSet` to `pointerClick`): the app answers it, never an editor,
    /// and `ControlHandling` refuses it.
    public var needsTheApp: Bool {
        switch self {
        case .ping, .apply, .undo, .redo, .flush:
            false
        case .scriptSet, .scriptHold, .scriptRelease, .takeStart, .takeStop, .takeStatus, .takeWait, .pointerMove, .pointerClick:
            true
        }
    }
}

/// A point on the screens, in points from the top left of the main display.
public struct ControlPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// A rectangle on the screens, in points from the top left of the main display.
public struct ControlRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// What a take records: an `area`, a `display` (1 is the main one, in the order of `NSScreen.screens`), an area on that
/// display, or a `window` (its id, or `app[/title]`). Nothing: the main display.
public struct TakeSource: Codable, Equatable, Sendable {
    public var area: ControlRect?
    public var display: Int?
    public var window: String?

    public init(area: ControlRect? = nil, display: Int? = nil, window: String? = nil) {
        self.area = area
        self.display = display
        self.window = window
    }
}

/// Where the voice is in the teleprompter's script.
public struct AgentVoiceStatus: Codable, Equatable, Sendable {
    /// Whether the voice follows the script.
    public var following: Bool
    /// The voice's language (`en-US`).
    public var language: String?
    /// How many words of the script the voice has said.
    public var word: Int
    /// How many words the script has, its cues left out.
    public var words: Int
    /// The last cue the voice reached, and the next one.
    public var lastCue: String?
    public var nextCue: String?
    /// Why the voice does not follow: `off`, `needsMacOS26`, `missingLanguage:<id>`, `noMicrophone` or `failed`.
    public var problem: String?

    public init(
        following: Bool, language: String?, word: Int, words: Int, lastCue: String?, nextCue: String?, problem: String?
    ) {
        self.following = following
        self.language = language
        self.word = word
        self.words = words
        self.lastCue = lastCue
        self.nextCue = nextCue
        self.problem = problem
    }

    /// Every key, a missing value as `null`: the document `toma take status --json` gives.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(following, forKey: .following)
        try container.encode(language, forKey: .language)
        try container.encode(word, forKey: .word)
        try container.encode(words, forKey: .words)
        try container.encode(lastCue, forKey: .lastCue)
        try container.encode(nextCue, forKey: .nextCue)
        try container.encode(problem, forKey: .problem)
    }
}

/// Where a take is: its `phase` (`idle`, `countingDown`, `starting`, `recording` or `stopping`), the countdown's
/// seconds left, the seconds recorded, its package, whether the teleprompter holds (`scriptHold`) and the voice.
public struct AgentStatus: Codable, Equatable, Sendable {
    public var phase: String
    public var countdown: Int?
    public var elapsed: Double?
    /// The take's package, an absolute path.
    public var project: String?
    public var held: Bool
    public var voice: AgentVoiceStatus

    public init(phase: String, countdown: Int?, elapsed: Double?, project: String?, held: Bool, voice: AgentVoiceStatus) {
        self.phase = phase
        self.countdown = countdown
        self.elapsed = elapsed
        self.project = project
        self.held = held
        self.voice = voice
    }

    /// Every key, a missing value as `null`: the document `toma take status --json` gives.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(phase, forKey: .phase)
        try container.encode(countdown, forKey: .countdown)
        try container.encode(elapsed, forKey: .elapsed)
        try container.encode(project, forKey: .project)
        try container.encode(held, forKey: .held)
        try container.encode(voice, forKey: .voice)
    }
}

/// The agent takes' end of the control socket, for `toma` and the MCP server: a request to the app, its failures said as
/// the API's errors, with what to do.
public enum AgentControl {
    static let notOpen = "Toma isn't open. Open Toma and try again."
    static let noAnswer = "Toma didn't answer in time."
    static let tooOld = "This Toma doesn't have agent takes. Update Toma."
    /// The start of what a `ControlServer` answers to a request it cannot read, an op it does not know included.
    static let notARequest = "the request is not one of"

    /// `request`'s answer from the app at `environment.controlSocket`, waited for `timeout` at most; cancelling the task
    /// stops waiting.
    /// - Throws: `notAvailable` without an app, or with one too old for the agent takes; `refused` when it did not
    ///   answer in time (or the wait was cancelled) or the connection failed; the answer's own error otherwise.
    public static func send(
        _ request: ControlRequest, environment: APIEnvironment, timeout: Duration
    ) async throws(APIError) -> ControlResponse {
        let response: ControlResponse
        do throws(ControlSocketError) {
            response = try await ControlClient.send(request, to: environment.controlSocket, timeout: timeout)
        } catch {
            throw apiError(error)
        }
        return try checked(response)
    }

    /// The API's error for a connection that failed.
    static func apiError(_ error: ControlSocketError) -> APIError {
        switch error {
        case .noServer, .pathTooLong, .notASocket:
            APIError(.notAvailable, notOpen)
        case .timedOut:
            APIError(.refused, noAnswer)
        case let .system(code):
            APIError(.refused, "Toma didn't answer (\(String(cString: strerror(code))), errno \(code)).")
        case .inUse:
            APIError(.refused, "Toma didn't answer.")
        }
    }

    /// `response` if it has no error; its error otherwise, an app's that does not know the op said as one too old.
    static func checked(_ response: ControlResponse) throws(APIError) -> ControlResponse {
        guard let error = response.error else { return response }
        if error.code == .invalidCommand, error.message.hasPrefix(notARequest) {
            throw APIError(.notAvailable, tooOld)
        }
        throw error
    }
}
