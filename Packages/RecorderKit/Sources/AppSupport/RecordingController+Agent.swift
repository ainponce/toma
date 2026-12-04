// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What an agent asks to record (`RecordingController.startForAgent`): the island's saved selection and quick settings
/// with the source the agent asked for, and the countdown to count instead of `RecorderSettings.countdown`.
public struct AgentTakeRequest: Sendable {
    public var selection: CaptureSelection
    public var settings: QuickSettings
    /// In seconds; `nil`: the setting's.
    public var countdown: Int?

    public init(selection: CaptureSelection, settings: QuickSettings, countdown: Int? = nil) {
        self.selection = selection
        self.settings = settings
        self.countdown = countdown
    }
}

/// How an agent's start ended (`RecordingController.startForAgent`).
public enum AgentStartOutcome: Equatable, Sendable {
    /// The take records into the package at this URL.
    case recording(URL)
    /// No take records, and why, in English for the agent.
    case refused(String)
}

/// The takes an agent starts and stops over the control socket (tomas dirigidas, "Arranque"): a start that can be awaited
/// and says why it cannot start, instead of opening the permissions or saying nothing.
extension RecordingController {
    public static let agentTakeRunning = "A take is already running."
    public static let agentNeedsScreenRecording = "Toma needs Screen Recording. Allow it in System Settings › Privacy & Security."
    public static let agentNeedsMicrophone = "Toma needs the microphone. Record once from Toma to allow it."
    /// An iPhone's or iPad's take needs the camera's permission instead of Screen Recording.
    public static let agentNeedsCamera = "Toma needs the camera. Record once from Toma to allow it."
    public static let agentStoppedBeforeRecording = "The take was stopped before it started recording."

    /// What a take that requires `permission` (`requiredPermission`) says without it.
    static func agentMissing(_ permission: PermissionKind) -> String {
        permission == .camera ? agentNeedsCamera : agentNeedsScreenRecording
    }

    /// What a take that could not start says: what the error says of itself if it does, its description otherwise.
    static func agentStartFailed(_ error: any Error) -> String {
        let bridged = error as NSError
        let said = (error as? any LocalizedError)?.errorDescription ?? bridged.userInfo[NSLocalizedDescriptionKey] as? String
        return "The take couldn't start: \(said ?? String(describing: error))"
    }

    /// Records `request` as `startRecording` does, the camera looking as `RecorderSettings.cameraStyle` says (read now),
    /// counting down `request.countdown` seconds instead of the setting if given, without changing it, and returns once
    /// the take records, with its package (`takePackageURL`). Never opens the permissions nor asks the system for one: it
    /// refuses at once while another take is in progress, without Screen Recording, and with a microphone it would
    /// record that is not allowed. A camera never asked for is left out (`TakeNotice.cameraAccessOff`). Refuses too once
    /// the controller is idle again without the take: why it could not start (`lastStartFailure`, also told to
    /// `showStartFailure`), or that it was stopped. `isAgentTake` from now until the take ends.
    public func startForAgent(_ request: AgentTakeRequest) async -> AgentStartOutcome {
        guard phase == .idle else { return .refused(Self.agentTakeRunning) }
        let take = TakeRequest(
            selection: request.selection, settings: request.settings, cameraStyle: SettingsStore(defaults: defaults).settings.cameraStyle)
        let required = requiredPermission(take)
        guard probe.state(of: required) == .granted else { return .refused(Self.agentMissing(required)) }
        if usesMicrophone(take), probe.state(of: .microphone) != .granted { return .refused(Self.agentNeedsMicrophone) }
        return await beginForAgent(take, countdown: request.countdown)
    }

    /// Closes the take as the user's stop does, saving it and opening its editor only if `openingEditor`, and returns
    /// once it is closed with its project (`lastSaved`); `nil` if this stop saved no take (none was recording, or it was
    /// stopped before it recorded).
    public func stopForAgent(openingEditor: Bool) async -> URL? {
        let before = lastSaved
        await stop(.save(opensEditor: openingEditor))
        guard let saved = lastSaved, saved != before else { return nil }
        return saved.projectURL
    }
}
