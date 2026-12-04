// SPDX-License-Identifier: GPL-3.0-or-later
import Analysis
import AppSupport
import CoreGraphics
import Foundation
import ProjectAPI
import Transcription

/// The agent takes' requests on the control socket (tomas dirigidas, `ControlRequest.Op.needsTheApp`), answered by the app
/// rather than an editor: an agent sets the teleprompter's script, holds it, starts and stops a take, waits for the voice
/// to reach a cue, and moves and clicks the real pointer. Each is answered on the main actor, which it never blocks: a
/// start, a stop and a wait suspend until they are over (a wait looks every `waitInterval`), and the pointer's events are
/// posted off the main thread (`PointerPoster`), one request after the other.
///
/// Nothing here asks for a permission: what is missing is said, with what to do (`notAvailable`). The pointer moves only
/// with "Allow Agents to Move the Pointer" on and Accessibility allowed: the socket takes any process of the user's.
@MainActor final class AgentControlHost {
    private let recording: RecordingController
    private let store: SettingsStore
    private let probe: any PermissionProbe
    /// The island's teleprompter, once the island is made.
    private let teleprompter: @MainActor () -> TeleprompterPanel?
    /// The pointer's requests, each after the one before.
    private var pointerWork: Task<Void, Never>?

    static let pointerOff = "Turn on Settings › Recording › Allow Agents to Move the Pointer."
    static let pointerNeedsAccessibility = "Toma needs Accessibility to move the pointer."
    static let notReady = "Toma isn't ready yet. Try again in a moment."
    static let noTake = "No take is recording."
    static let nothingSaved = "The take was stopped before it recorded anything."
    /// How long a wait without a `timeout` lasts, and the longest one.
    static let defaultWait = 180.0
    static let longestWait = 3600.0
    /// How often a wait looks where the voice is.
    static let waitInterval = Duration.milliseconds(50)
    /// The longest move, in milliseconds.
    static let longestMove = 60_000

    /// `teleprompter`: the island's (`IslandPanel.teleprompterPanel`), `nil` until it is made.
    init(
        recording: RecordingController, store: SettingsStore, probe: any PermissionProbe,
        teleprompter: @escaping @MainActor () -> TeleprompterPanel?
    ) {
        self.recording = recording
        self.store = store
        self.probe = probe
        self.teleprompter = teleprompter
    }

    /// The answer to `request`, one of the agent takes' ops.
    func answer(_ request: ControlRequest) async -> ControlResponse {
        switch request.op {
        case .scriptSet: return await setScript(request)
        case .scriptHold, .scriptRelease:
            guard let teleprompter = teleprompter() else { return .refused(APIError(.refused, Self.notReady)) }
            if request.op == .scriptHold { teleprompter.hold() } else { teleprompter.release() }
            return .agent(status: status())
        case .takeStart: return await start(request)
        case .takeStop: return await stop(request)
        case .takeStatus: return .agent(status: status())
        case .takeWait: return await wait(request)
        case .pointerMove: return await pointer(request, clicking: false)
        case .pointerClick: return await pointer(request, clicking: true)
        case .ping, .apply, .undo, .redo, .flush:
            return .refused(APIError(.invalidCommand, "\(request.op.rawValue) is an editor's, not an agent take's"))
        }
    }

    // MARK: - The script

    /// `scriptSet`: the script, its cues checked (`ScriptCues(parsing:)`), into the teleprompter, on and following the voice
    /// in `language`; a `warning` if the voice cannot follow it there.
    private func setScript(_ request: ControlRequest) async -> ControlResponse {
        guard let script = request.script else { return Self.invalid("scriptSet needs a script.") }
        do throws(ScriptCues.Problem) {
            _ = try ScriptCues(parsing: script)
        } catch {
            return Self.invalid(Self.message(error))
        }
        guard let teleprompter = teleprompter() else { return .refused(APIError(.refused, Self.notReady)) }
        let language = request.language?.trimmingCharacters(in: .whitespacesAndNewlines)
        let asked = language?.isEmpty == false ? language : nil
        teleprompter.setScript(script, language: asked)
        return .agent(warning: Self.warning(await TeleprompterVoice.availability(in: asked)))
    }

    static func message(_ problem: ScriptCues.Problem) -> String {
        switch problem {
        case .duplicate(let name): "The cue [[\(name)]] is in the script more than once."
        case .invalidName(let name): "[[\(name)]] isn't a cue: a cue's name has only letters, digits, “.”, “_” and “-”."
        }
    }

    /// What keeps the voice from following a script, if anything.
    static func warning(_ availability: LiveSpeechAvailability) -> String? {
        switch availability {
        case .available: nil
        case .needsMacOS26:
            "The voice can't follow the script: Follow the Voice needs macOS 26. The teleprompter goes up at its speed instead."
        case .modelNotInstalled(let language):
            "The voice can't follow the script in \(language): its speech model isn't on this Mac. Download the language in an editor's Captions, or turn on the system's dictation in it."
        case .notOnThisMac, .noLanguage:
            "The voice can't follow the script: this Mac can't transcribe speech."
        }
    }

    // MARK: - The take

    /// `takeStart`: records the island's saved selection and quick settings with the source asked for
    /// (`AgentSourceResolver`), the microphone on (the voice follows it) and the camera off unless it is allowed; answers
    /// once it records, with its package, or with why it cannot.
    private func start(_ request: ControlRequest) async -> ControlResponse {
        guard recording.phase == .idle else { return .refused(APIError(.refused, RecordingController.agentTakeRunning)) }
        let selection: CaptureSelection
        do throws(AgentTakeError) {
            selection = try self.selection(for: request.source ?? TakeSource())
        } catch {
            switch error {
            case .invalid(let why): return Self.invalid(why)
            }
        }
        let settings = store.settings
        let take = AgentTakeRequest(selection: selection, settings: settings.quick, countdown: request.countdown == false ? 0 : nil)
        switch await recording.startForAgent(take) {
        case .recording(let package):
            return .agent(status: status(), project: Self.path(of: package))
        case .refused(let why):
            let missing = [
                RecordingController.agentNeedsScreenRecording, RecordingController.agentNeedsMicrophone,
                RecordingController.agentNeedsCamera,
            ]
            return .refused(APIError(missing.contains(why) ? .notAvailable : .refused, why))
        }
    }

    /// The selection a take of `source` records: the island's saved one (the main display's alone without one), with the
    /// source resolved among the displays and the windows on the screen now (an app's ordinary windows, not Toma's).
    private func selection(for source: TakeSource) throws(AgentTakeError) -> CaptureSelection {
        var area: CGRect?
        if let asked = source.area {
            guard [asked.x, asked.y, asked.width, asked.height].allSatisfy(\.isFinite) else {
                throw .invalid("The area's numbers must be finite.")
            }
            area = CGRect(x: asked.x, y: asked.y, width: asked.width, height: asked.height)
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let recordable = { (window: WindowCandidate) in window.layer == 0 && window.ownerPID != ownPID }
        var windows = WindowList.onScreen().filter(recordable)
        // A window asked for by its number may be on another desktop.
        if let query = source.window?.trimmingCharacters(in: .whitespaces), let id = UInt32(query),
            !windows.contains(where: { $0.windowID == id }), let window = WindowList.window(id), recordable(window)
        {
            windows.append(window)
        }
        let resolved = try AgentSourceResolver.resolve(
            AgentSource(area: area, display: source.display, window: source.window), displays: LiveTakeEnvironment.displays(),
            windows: windows)
        var selection = store.settings.selection ?? .mainDisplay(resolved.displayID)
        selection.mode = resolved.mode
        selection.displayIDs = [resolved.displayID]
        if let area = resolved.area { selection.area = area }
        if let window = resolved.window {
            selection.windowID = window.windowID
            selection.windowOwner = WindowList.owner(of: window)
        }
        // The voice follows the microphone; a camera never allowed is never asked for.
        if selection.microphone == .off { selection.microphone = .systemDefault }
        if probe.state(of: .camera) != .granted { selection.camera = .off }
        return selection
    }

    /// `takeStop`: closes the take, its editor opened only if asked, and answers with its package.
    private func stop(_ request: ControlRequest) async -> ControlResponse {
        guard recording.phase != .idle else { return .refused(APIError(.refused, Self.noTake)) }
        guard let project = await recording.stopForAgent(openingEditor: request.openEditor ?? false) else {
            return .refused(APIError(.refused, Self.nothingSaved))
        }
        return .agent(project: Self.path(of: project))
    }

    // MARK: - Where the take and the voice are

    /// The take's phase, countdown, time and package, the hold, and the voice.
    func status() -> AgentStatus {
        status(teleprompter()?.reading)
    }

    private func status(_ reading: TeleprompterPanel.Reading?) -> AgentStatus {
        let phase = recording.phase
        var countdown: Int?
        var elapsed: Double?
        var isRecording = false
        switch phase {
        case .countingDown(let remaining): countdown = remaining
        case .recording:
            isRecording = true
            elapsed = Double(recording.elapsed(at: Date()).components.seconds)
        case .idle, .starting, .stopping: break
        }
        let voice: AgentVoiceStatus
        if let reading {
            let problem = Self.problem(reading)
            let cues = reading.cues.neighbors(at: reading.word)
            voice = AgentVoiceStatus(
                following: problem == nil && isRecording, language: reading.language, word: reading.word,
                words: reading.words, lastCue: cues.last, nextCue: cues.next, problem: problem)
        } else {
            voice = AgentVoiceStatus(following: false, language: nil, word: 0, words: 0, lastCue: nil, nextCue: nil, problem: "off")
        }
        return AgentStatus(
            phase: Self.name(phase), countdown: countdown, elapsed: elapsed,
            project: recording.takePackageURL.map(Self.path(of:)), held: reading?.isHeld ?? false, voice: voice)
    }

    /// A package's path as `toma` prints paths: without the trailing slash a directory URL carries.
    static func path(of package: URL) -> String {
        let path = package.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    static func name(_ phase: RecordingController.Phase) -> String {
        switch phase {
        case .idle: "idle"
        case .countingDown: "countingDown"
        case .starting: "starting"
        case .recording: "recording"
        case .stopping: "stopping"
        }
    }

    /// Why the voice does not follow the script: `off` (the teleprompter or Follow the Voice off), or its note.
    static func problem(_ reading: TeleprompterPanel.Reading) -> String? {
        guard reading.isOn, reading.followsVoice else { return "off" }
        switch reading.note {
        case nil: return nil
        case .needsMacOS26: return "needsMacOS26"
        case .missingLanguage(let language): return "missingLanguage:\(language)"
        case .noMicrophone: return "noMicrophone"
        case .failed: return "failed"
        }
    }

    /// `takeWait`: answers once the voice reaches `cue` (at once if it did), with the status; refused at once if the script
    /// has no such cue, no take records or the voice does not follow, and once `timeout` is over, with the status.
    private func wait(_ request: ControlRequest) async -> ControlResponse {
        guard var cue = request.cue?.trimmingCharacters(in: .whitespaces), !cue.isEmpty else {
            return Self.invalid("takeWait needs a cue.")
        }
        if cue.hasPrefix("[["), cue.hasSuffix("]]"), cue.count > 4 { cue = String(cue.dropFirst(2).dropLast(2)) }
        let timeout = request.timeout ?? Self.defaultWait
        guard timeout.isFinite, timeout >= 0 else {
            return .refused(APIError(.outOfRange, "The timeout must be a number of seconds, 0 or more."))
        }
        guard teleprompter() != nil else { return .refused(APIError(.refused, Self.notReady)) }
        let deadline = ContinuousClock.now + .seconds(min(timeout, Self.longestWait))
        while true {
            let reading = teleprompter()?.reading
            let status = status(reading)
            guard let reading, let cueWord = reading.cues.cues[cue] else {
                return Self.answer(APIError(.invalidCommand, "The script has no cue [[\(cue)]]."), status: status)
            }
            switch CueWait.decide(cueWord: cueWord, word: reading.word, phase: recording.phase, problem: status.voice.problem) {
            case .reached: return .agent(status: status)
            case .fail(let why): return Self.answer(APIError(.refused, why), status: status)
            case .wait: break
            }
            guard ContinuousClock.now < deadline else {
                return Self.answer(APIError(.refused, "Timed out waiting for [[\(cue)]]."), status: status)
            }
            try? await Task.sleep(for: Self.waitInterval)
        }
    }

    // MARK: - The pointer

    /// `pointerMove`, `pointerClick`: the real pointer moved to `point` (in `durationMs`, or as long as its distance asks)
    /// and, for a click, the left button pressed and released there; answered once it is done.
    private func pointer(_ request: ControlRequest, clicking: Bool) async -> ControlResponse {
        guard store.settings.allowsAgentPointer else { return .refused(APIError(.notAvailable, Self.pointerOff)) }
        guard probe.state(of: .accessibility) == .granted else {
            return .refused(APIError(.notAvailable, Self.pointerNeedsAccessibility))
        }
        guard let point = request.point else { return Self.invalid("\(request.op.rawValue) needs a point.") }
        let target = CGPoint(x: point.x, y: point.y)
        let onADisplay = LiveTakeEnvironment.displays().contains { display in
            CGRect(x: display.frame.x, y: display.frame.y, width: display.frame.width, height: display.frame.height).contains(target)
        }
        guard point.x.isFinite, point.y.isFinite, onADisplay else {
            return .refused(APIError(.outOfRange, "The point (\(point.x), \(point.y)) isn't on any display."))
        }
        if !clicking, let duration = request.durationMs, !(0...Self.longestMove).contains(duration) {
            return .refused(APIError(.outOfRange, "durationMs must be from 0 to \(Self.longestMove)."))
        }
        let milliseconds = clicking ? nil : request.durationMs.map(Double.init)
        await inTurn {
            if clicking {
                await PointerPoster.click(at: target)
            } else {
                await PointerPoster.move(to: target, milliseconds: milliseconds)
            }
        }
        return .agent()
    }

    /// Runs `work` once the pointer's requests before it are done.
    private func inTurn(_ work: @escaping @Sendable () async -> Void) async {
        let previous = pointerWork
        let mine = Task {
            await previous?.value
            await work()
        }
        pointerWork = mine
        await mine.value
    }

    // MARK: - Answers

    private static func invalid(_ message: String) -> ControlResponse {
        .refused(APIError(.invalidCommand, message))
    }

    /// Refused with `error`, saying where the take and the voice are.
    private static func answer(_ error: APIError, status: AgentStatus) -> ControlResponse {
        ControlResponse(handled: true, results: [], error: error, failedIndex: nil, status: status)
    }
}
