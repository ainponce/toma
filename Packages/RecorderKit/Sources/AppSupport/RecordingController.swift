// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation
import ProjectFormat
import Recording
import os

/// Records takes of what the user chose, one at a time, each into a new project in
/// `environment.projectsFolder`, with the chosen camera, microphone and system audio when they are allowed. Once a
/// stop has closed the take it is saved (`lastSaved`), and the editor opens on it unless
/// `RecorderSettings.afterStop` says to stay. Every take is counted down first (`RecorderSettings.countdown`).
/// While recording, the user can pause the take, mark moments of it, and restart it: the take goes to the
/// trash and a new one starts. Its hooks (`TakeHooks`, Do Not Disturb) run from before the countdown until the last
/// take of a request is closed, restarts included.
///
/// A re-record (`startRerecord`, phase 3 design §8.2) records into the package the editor has open instead, as its
/// next take, with the same rules: no project is made, and none is ever trashed or removed, nor any take of it (a
/// restart leaves its take there, unused). Its editor is never opened: `rerecordEnded` tells, once, how it ended.
@MainActor @Observable
public final class RecordingController {
    public enum Phase: Equatable, Sendable {
        case idle
        /// Counting down before the take: nothing is recorded, nor any project made, until it is over. The
        /// seconds left.
        case countingDown(remaining: Int)
        /// Checking permissions and starting the sources.
        case starting
        case recording(since: Date)
        /// Closing the take.
        case stopping
    }

    public private(set) var phase = Phase.idle
    /// The system paused the take (the screen is locked or the Mac sleeps): nothing is recorded until it
    /// resumes. The user's own pause is `isUserPaused`.
    public private(set) var isPaused = false
    /// The user paused the take (`togglePause()`): nothing is recorded until they resume it.
    public internal(set) var isUserPaused = false
    /// What the user should know about the current or the last take, oldest first: at most
    /// `maximumNotices`, never the same one twice in a row.
    public internal(set) var notices: [TakeNotice] = []
    /// Why closing the current or the last take failed in part (`TakeNotice.closedWithError`).
    public internal(set) var lastCloseError: (any Error)?
    /// The project of the last take recorded or recovered.
    public internal(set) var lastProjectURL: URL? {
        didSet { defaults.set(lastProjectURL?.path, forKey: Self.lastProjectKey) }
    }
    /// The last take a stop closed and kept: the user's stop or the disk's, also when closing it failed in
    /// part (`closedWithError`). Not a take that was restarted, nor one closed to quit.
    public private(set) var lastSaved: SavedTake?
    /// The packages a take of this launch recorded something into, by their folder (`PackageIdentity`, so a rename or a
    /// move on their volume keeps them): `recordedThisSession(_:)`.
    @ObservationIgnored private var recordedPackages: Set<PackageIdentity> = []
    /// What the take was asked to record, from the countdown until the controller is idle again, with the camera
    /// style in force (`setCameraStyle`). A restart records it again, and does not change it.
    public internal(set) var currentRequest: TakeRequest?
    /// The start waits for the answer to a system permission prompt: the island makes room for it.
    public private(set) var isAskingPermission = false
    /// Goes up by one each time a take starts recording, also the new take of each restart: the teleprompter
    /// goes back to the top of the script when it changes.
    public private(set) var takeSerial = 0
    /// The take is an agent's (`startForAgent`): from then until the controller is idle again, its restarts included.
    public private(set) var isAgentTake = false
    /// Why the last start ended without a take, if it did not end because it was stopped: the failure `showStartFailure`
    /// was told, or the permission it found missing once the countdown was over. `nil` from the countdown of each start.
    public private(set) var lastStartFailure: String?

    /// From the moment a take is asked for (its countdown included) until it is closed.
    public var isRecording: Bool { phase != .idle }

    /// The hooks' `takeDidEnd` still runs after a start that ended without a take (Do Not Disturb going off): a quit
    /// waits for it as for a take (`stop(openingEditor:)`).
    public var isEndingHooks: Bool { endingHooks != nil }

    /// Whether the take records a microphone: from the moment it starts with one (also while it starts,
    /// once the permissions say it will) until the microphone is lost or the take ends.
    public private(set) var recordsMicrophone = false

    /// The peak of the microphone's last block, in dBFS, while a take records it; `AudioPeak.silence`
    /// otherwise. Read it as often as it is drawn: it is not observed.
    public var microphoneLevel: Float {
        take?.microphoneMeter?.peakDecibels ?? AudioPeak.silence
    }

    public var hasLastProject: Bool {
        lastProjectURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// The package the open take records into, from the moment it has one until it is closed.
    public var takePackageURL: URL? { take?.package.url }

    /// The folder new projects go to, and recovery looks in.
    public var projectsFolder: URL { environment.projectsFolder }

    /// Set by the app delegate.
    @ObservationIgnored public var openEditor: (URL, String?) -> Void = { _, _ in }
    @ObservationIgnored public var openOnboarding: () -> Void = {}
    @ObservationIgnored public var recordingStateChanged: () -> Void = {}
    /// The take's package changed: a take opened its project (a restart's new take included) or was closed. Read
    /// `takePackageURL`.
    @ObservationIgnored public var takePackageChanged: () -> Void = {}
    /// A take could not start, and nobody stopped it: says why.
    @ObservationIgnored public var showStartFailure: (any Error) -> Void = { _ in }
    /// Confirms what the user just did: a marker written, a pause on, a restarted take in the trash, a
    /// countdown cancelled.
    @ObservationIgnored public var onConfirmation: (IslandConfirmation) -> Void = { _ in }
    /// A re-record ended (`startRerecord`, `cancelRerecord`): told once for each, after its take is closed and saved, or
    /// once nothing more will be recorded for it, with the target `startRerecord` was given. Set by the app delegate.
    @ObservationIgnored public var rerecordEnded: (RerecordTarget, RerecordOutcome) -> Void = { _, _ in }
    /// The script to save into the project of each take as it starts recording (plan 3d, decision 11), asked with the
    /// take's re-record target (`nil` for a take in a new project): the teleprompter's, if it is on; `nil` (or an empty
    /// text) saves none. Read once the take records, never while it counts down; written off the main thread
    /// (`ProjectPackage.writeScript`), and a failure is only logged. A re-record never replaces a script its package
    /// already has (`script.txt` there, of any kind): during a re-record the teleprompter owns that one and saves its
    /// edits itself.
    @ObservationIgnored public var scriptToSave: @MainActor (_ target: RerecordTarget?) -> String? = { _ in nil }

    private static let lastProjectKey = "lastProjectPath"
    private static let maximumNotices = 6
    /// How often the microphone is checked for silence.
    private static let silenceCheckInterval = Duration.milliseconds(250)
    static let logger = Logger(subsystem: "dev.toma.Toma", category: "Recording")

    /// What closing a take found.
    struct ClosedTake {
        /// The take's ID, if its start returned one.
        var takeID: String?
        /// The take started, so something was recorded.
        var opened = true
        /// The take as it was closed, unless closing it failed.
        var record: TakeRecord?
        var error: (any Error)?
    }

    /// What a take holds while it is open.
    struct Take {
        let recording: any TakeRecording
        let package: ProjectPackage
        /// The take's `start()`, which a stop waits for before stopping.
        let starting: Task<String, any Error>
        /// Hears the take's warnings; ends when they do, once the take is closed or has failed to start.
        let warnings: Task<Void, Never>
        /// The take's microphone, metered.
        let microphoneMeter: MeteredSource?
        /// The kind of each of its sources, by track ID: what a saved take says it recorded if closing it
        /// failed before it could say so.
        let trackKinds: [TrackKind]
        /// The re-record it is part of (`TakeRequest.target`): its package is the editor's.
        let target: RerecordTarget?
    }

    /// What happens once a stop has closed its take.
    enum StopOutcome: Equatable {
        /// Quitting or powering off: nothing opens, and the take is not saved for the island.
        case quit
        /// The take is saved (`lastSaved`), and its editor opens if `opensEditor`.
        case save(opensEditor: Bool)

        /// Two stops came for one take: quitting wins, and the editor opens only if both asked for it.
        func joined(with other: StopOutcome?) -> StopOutcome {
            switch (self, other) {
            case (.quit, _), (_, .quit?): .quit
            case (.save(let opens), .save(let otherOpens)?): .save(opensEditor: opens && otherOpens)
            case (.save, nil): self
            }
        }
    }

    @ObservationIgnored let probe: any PermissionProbe
    @ObservationIgnored let environment: TakeEnvironment
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private let hooks: (any TakeHooks)?
    /// `takeWillStart` was called, and its `takeDidEnd` is still owed (`endHooks()`).
    @ObservationIgnored private var hooksBegan = false
    /// What the hooks' `takeWillStart` could not do (`TakePreparation.notices`): it holds for every take they wrap,
    /// so a restart says it again.
    @ObservationIgnored private var hookNotices: [TakeNotice] = []
    /// The hooks' `takeDidEnd` in progress: the next `takeWillStart` waits for it, and so does a stop.
    @ObservationIgnored private var endingHooks: Task<Void, Never>?
    /// The hooks' `takeDidStart` calls, each made once the one before has returned; `takeDidEnd` waits for them.
    @ObservationIgnored private var startedHooks: Task<Void, Never>?
    @ObservationIgnored var take: Take?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    /// Closes the take: a stop's, or a restart's until the new take starts.
    @ObservationIgnored var stopTask: Task<Void, Never>?
    /// Set by a stop that came before the take had a recording: the start gives up.
    @ObservationIgnored private var startCancelled = false
    /// The take's pause, resume and marker requests, each sent once the one before has returned.
    @ObservationIgnored var userRequests: Task<Void, Never>?
    /// The pauses and resumes sent to the take that have not returned yet.
    @ObservationIgnored var pendingPauseRequests = 0
    /// Whether the user's pause is on, as the take last accepted it.
    @ObservationIgnored var acceptedUserPause = false
    /// Tells the take's notices when its microphone hears nothing (`SilenceWatch`).
    @ObservationIgnored private var silenceWatch: Task<Void, Never>?
    /// The current take stopped by itself because the disk is full.
    @ObservationIgnored var autoStopped = false
    /// `stopTask` is a restart closing its take.
    @ObservationIgnored var isRestarting = false
    /// A stop came while a restart closed its take: the restart ends as that stop (`nil`: no stop came), or
    /// as all of them joined (`StopOutcome.joined`).
    @ObservationIgnored var stopDuringRestart: StopOutcome?
    /// The markers the take has written.
    @ObservationIgnored var markersWritten = 0
    /// The scripts being written (`scriptToSave`), each after the one before.
    @ObservationIgnored private var scriptWrites: Task<Void, Never>?
    /// The re-record `startRerecord` began and `rerecordEnded` has not told yet.
    @ObservationIgnored private var pendingRerecord: PendingRerecord?
    /// What an agent's take counts down instead of `RecorderSettings.countdown`, its restarts too; `nil`: the setting.
    @ObservationIgnored private var agentCountdown: Int?
    /// The agent's `startForAgent`, waiting until its take records or the controller is idle again.
    @ObservationIgnored private var agentStart: CheckedContinuation<AgentStartOutcome, Never>?

    /// A re-record from its start until its end is told.
    private struct PendingRerecord {
        /// As `startRerecord` was given it: what `rerecordEnded` tells.
        let target: RerecordTarget
        /// Its package's, as it began: a target recomputed later (another `scriptWord`, another form of the URL, the URL
        /// after a rename or a move on the volume) still names it (`isPending`).
        let identity: PackageIdentity?
        /// `cancelRerecord` cancelled it before it recorded: it ends as `.nothing`, whatever its take did.
        var cancelled = false
    }
    private(set) var recordedTime = RecordedTime()

    public init(
        probe: any PermissionProbe, environment: TakeEnvironment, defaults: UserDefaults = .standard,
        hooks: (any TakeHooks)? = nil
    ) {
        self.probe = probe
        self.environment = environment
        self.defaults = defaults
        self.hooks = hooks
        lastProjectURL = defaults.string(forKey: Self.lastProjectKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// The time the take in progress has recorded by `date`, in whole seconds and without its pauses;
    /// zero when no take is recording.
    public func elapsed(at date: Date) -> Duration {
        guard case .recording = phase else { return .zero }
        return recordedTime.elapsed(at: date)
    }

    // MARK: - Start

    /// Records `selection` with `settings`, once the countdown is over, the camera looking as
    /// `RecorderSettings.cameraStyle` says (read now). A microphone, a camera or system audio that is `.off` is
    /// neither asked for nor missed. Without screen recording the permissions open, and nothing counts down; an iPhone
    /// or iPad needs the camera's permission instead, which the take asks for as it starts if it was never asked (as
    /// it does for the camera), and the permissions open once it was refused.
    public func startRecording(selection: CaptureSelection, settings: QuickSettings) {
        guard phase == .idle else { return }
        let request = TakeRequest(
            selection: selection, settings: settings, cameraStyle: SettingsStore(defaults: defaults).settings.cameraStyle)
        guard mayStart(request) else {
            openOnboarding()
            return
        }
        begin(request, carrying: [], restarting: false)
    }

    /// Starts a take of `request` for an agent (`startForAgent`, which checked that it may start), as `startRecording`
    /// does, counting down `countdown` seconds instead of `RecorderSettings.countdown` if given (its restarts too); returns
    /// once it records, with its package, or once the controller is idle again without it, with why.
    func beginForAgent(_ request: TakeRequest, countdown: Int?) async -> AgentStartOutcome {
        isAgentTake = true
        agentCountdown = countdown.map { max(0, $0) }
        return await withCheckedContinuation { continuation in
            agentStart?.resume(returning: .refused(Self.agentTakeRunning))
            agentStart = continuation
            begin(request, carrying: [], restarting: false)
        }
    }

    /// Records `selection` with `settings` into the package of `target` as its next take (phase 3 design §8.2), as
    /// `startRecording` does, the camera looking like `cameraStyle` (the style in force under the editor's playhead). The
    /// package is the editor's: no project is made, and neither it nor any take of it is ever trashed or removed, also
    /// when the start fails, is cancelled or is restarted. Its editor is never opened: `rerecordEnded(target, …)` tells
    /// once how the re-record ended, `.nothing` at once if another take is already in progress or the permissions open.
    /// Asked again for the package of the re-record in progress (`isPending`), nothing: that one tells its own end.
    public func startRerecord(into target: RerecordTarget, selection: CaptureSelection, settings: QuickSettings, cameraStyle: CameraStyle) {
        guard phase == .idle else {
            if !isPending(target) { rerecordEnded(target, .nothing) }
            return
        }
        let request = TakeRequest(selection: selection, settings: settings, cameraStyle: cameraStyle, target: target)
        guard mayStart(request) else {
            openOnboarding()
            rerecordEnded(target, .nothing)
            return
        }
        pendingRerecord = PendingRerecord(target: target, identity: PackageIdentity(target.packageURL))
        begin(request, carrying: [], restarting: false)
    }

    /// Cancels the re-record of `target`'s package (`isPending`) while it counts down or starts: nothing of it is used,
    /// and it ends as `.nothing`, once (a take its start had opened is closed and stays in the package, unused, as any
    /// restarted one). Once it records, or while it closes, nothing: it goes on, and tells its own end (the island stops
    /// or restarts it). Without a re-record of that package (the island asked for a source of one and was closed without
    /// recording), `rerecordEnded(target, .nothing)` at once.
    public func cancelRerecord(_ target: RerecordTarget) {
        guard isPending(target) else {
            rerecordEnded(target, .nothing)
            return
        }
        switch phase {
        case .countingDown, .starting:
            pendingRerecord?.cancelled = true
            // Closed as a quit: not saved for the island, and no editor opens.
            Task { await stop(.quit) }
        case .idle, .recording, .stopping:
            break
        }
    }

    /// Whether `target` names the package of the re-record in progress: by its identity (`PackageIdentity`), so a target
    /// recomputed with another `scriptWord`, another form of the URL or the URL after a rename is the same; by the
    /// standardized URL when either identity cannot be read.
    private func isPending(_ target: RerecordTarget) -> Bool {
        guard let pending = pendingRerecord else { return false }
        if let identity = pending.identity, let other = PackageIdentity(target.packageURL) { return identity == other }
        return pending.target.packageURL.standardizedFileURL == target.packageURL.standardizedFileURL
    }

    /// Tells the re-record in progress that it ended as `outcome` (`.nothing` if it was cancelled), once: it is no longer
    /// in progress.
    private func tellRerecordEnded(_ outcome: RerecordOutcome) {
        guard let pending = pendingRerecord else { return }
        pendingRerecord = nil
        rerecordEnded(pending.target, pending.cancelled ? .nothing : outcome)
    }

    /// Whether a take of `request` may start: what it requires is allowed (`RecordingPreflight`), or is the camera's
    /// that an iPhone needs and was never asked for (the take asks as it starts).
    private func mayStart(_ request: TakeRequest) -> Bool {
        let required = requiredPermission(request)
        let canRecord = RecordingPreflight.evaluate(probe: probe, wanted: wantedPermissions(request), required: required).canRecord
        return canRecord || (required == .camera && probe.state(of: .camera) == .notDetermined)
    }

    /// Starts a take of `request`, counting down `RecorderSettings.countdown` seconds first (read now, so a
    /// change applies from the next take or restart), or an agent's countdown; `carried` is what the user should still
    /// know about the take it restarts. A restart does not ask for permissions again.
    func begin(_ request: TakeRequest, carrying carried: [TakeNotice], restarting: Bool) {
        startCancelled = false
        lastStartFailure = nil
        currentRequest = request
        // From the countdown on, what was said about the last take no longer applies: its notices go, so a
        // new take that says the same again is heard as new (the island shows new notices).
        notices = carried
        if !carried.contains(.closedWithError) { lastCloseError = nil }
        let countdown = agentCountdown ?? SettingsStore(defaults: defaults).settings.countdown
        setPhase(countdown > 0 ? .countingDown(remaining: countdown) : .starting)
        startTask = Task { await start(request, carrying: carried, countdown: countdown, restarting: restarting) }
    }

    /// Chosen, and the Mac has one.
    func usesMicrophone(_ request: TakeRequest) -> Bool {
        request.selection.microphone != .off && environment.hasMicrophone()
    }

    /// What the preflight asks about: the permission the take requires (`requiredPermission`), the microphone, the
    /// camera and system audio when the take uses them, Input Monitoring when "Record Keys to Show Them" is on
    /// (`RecorderSettings.recordKeys`) and Accessibility when "Follow Keyboard Focus" is (`recordFocus`), both read now, so a
    /// change applies from the next take or restart. Neither is ever asked for by a take: only the settings do (a system
    /// prompt would be in the video). An iPhone's take never wants them: it records nothing of the Mac's input.
    private func wantedPermissions(_ request: TakeRequest) -> Set<PermissionKind> {
        var wanted: Set<PermissionKind> = [requiredPermission(request)]
        if usesMicrophone(request) { wanted.insert(.microphone) }
        if request.selection.camera != .off { wanted.insert(.camera) }
        if request.selection.systemAudio != .off { wanted.insert(.systemAudio) }
        if request.selection.mode != .device {
            let settings = SettingsStore(defaults: defaults).settings
            if settings.recordKeys { wanted.insert(.inputMonitoring) }
            if settings.recordFocus { wanted.insert(.accessibility) }
        }
        return wanted
    }

    /// What a take of `request` cannot do without: screen recording; for an iPhone or iPad, which AVFoundation records
    /// as it does a camera, the camera's permission (and never screen recording).
    func requiredPermission(_ request: TakeRequest) -> PermissionKind {
        request.selection.mode == .device ? .camera : .screenRecording
    }

    /// The notices of the take start as `carried`, which stay whether or not it starts. An agent's take never asks for a
    /// permission nor opens the permissions: what it lacks is its `lastStartFailure`.
    private func start(_ request: TakeRequest, carrying carried: [TakeNotice], countdown: Int, restarting: Bool) async {
        var request = request
        let forAgent = isAgentTake
        let wantsMicrophone = request.selection.microphone != .off
        let usesMicrophone = usesMicrophone(request)
        let wantsCamera = request.selection.camera != .off
        let required = requiredPermission(request)
        // Never asked: the system asks now, while the countdown shows its first second, and the take starts with
        // the answer (the prompt is gone by then, so it is not in the video). System audio is never asked for here:
        // its prompt does not wait for an answer. An iPhone needs the camera's, with the Mac's camera or without it.
        if !restarting {
            if usesMicrophone, !forAgent { await askIfNeverAsked(.microphone) }
            if wantsCamera || required == .camera, !forAgent { await askIfNeverAsked(.camera) }
            // Once the permissions are answered, with the countdown on screen and before its first second, so the
            // notifications are quiet while it runs. A restart keeps what they prepared, as it keeps the permissions.
            if !startCancelled { await beginHooks(for: &request) }
        } else {
            // The hooks still wrap the take: what they could not do still holds.
            for notice in hookNotices { addNotice(notice) }
        }

        // A stop during the countdown cancels this task: the wait in progress ends at once. A stop during the hooks
        // waits for them, and ends the start here.
        do {
            for remaining in stride(from: countdown, to: 0, by: -1) {
                guard !startCancelled else { throw CancellationError() }
                try await environment.sleep(.seconds(1))
                guard !startCancelled, !Task.isCancelled else { throw CancellationError() }
                if remaining > 1 { setPhase(.countingDown(remaining: remaining - 1)) }
            }
        } catch {
            // Stopped while counting down: nothing was made, and nothing the hooks said applies. Idle at once; the
            // hooks end after (a stop waits for them).
            notices = carried
            setPhase(.idle)
            onConfirmation(.countdownCancelled)
            endedWithoutATake(request)
            await endHooks()
            return
        }
        let wanted = wantedPermissions(request)
        let preflight = RecordingPreflight.evaluate(probe: probe, wanted: wanted, required: required)
        guard preflight.canRecord, !startCancelled else {
            notices = carried
            if !startCancelled { lastStartFailure = Self.agentMissing(required) }
            setPhase(.idle)
            // Screen recording was turned off meanwhile (an iPhone's camera permission, or refused when asked).
            if !startCancelled, !forAgent { openOnboarding() }
            endedWithoutATake(request)
            await endHooks()
            return
        }
        // What the take is about to record, until its sources say (`attempt`).
        recordsMicrophone = preflight.recordMicrophone
        setPhase(.starting)

        if wantsMicrophone, !usesMicrophone {
            addNotice(.noMicrophone)
        } else if usesMicrophone, !preflight.recordMicrophone {
            addNotice(.microphoneAccessOff)
        }
        if wantsCamera, !preflight.granted.contains(.camera) { addNotice(.cameraAccessOff) }
        if request.selection.systemAudio != .off, probe.state(of: .systemAudio) == .notDetermined {
            addNotice(.systemAudioNotRequested)
        }
        // The keys are wanted but not allowed: the take records without them (the settings are where it is asked for).
        if wanted.contains(.inputMonitoring), !preflight.granted.contains(.inputMonitoring) { addNotice(.keysNotRecorded) }
        // The same for the keyboard focus and Accessibility: the take records without it.
        if wanted.contains(.accessibility), !preflight.granted.contains(.accessibility) { addNotice(.keyboardFocusNotRecorded) }

        while true {
            switch await attempt(request, granted: preflight.granted) {
            case .started, .handedToStop:
                return
            case .cancelled:
                // No take was recorded: nothing said about it applies.
                notices = carried
                setPhase(.idle)
                endedWithoutATake(request)
                await endHooks()
                return
            case .failed(let error, let failedOptional):
                // A broken camera, microphone or system audio must not keep the screen from being recorded: again, in
                // a new project (a re-record's in its package, as the next take), without every one that failed so
                // far, while each attempt fails for one not left out yet (once for each kind at most). The failed
                // projects and takes are left as they are.
                let newlyFailed = failedOptional.filter { !request.skipping.contains($0) }
                if !newlyFailed.isEmpty, !startCancelled {
                    let kinds = newlyFailed.map(\.rawValue).joined(separator: ", ")
                    let place = request.target == nil ? "in a new project" : "in the same project, as its next take"
                    Self.logger.notice("Could not start \(kinds, privacy: .public); recording again without it, \(place, privacy: .public)")
                    for kind in newlyFailed { addNotice(.optionalSourceFailedToStart(kind)) }
                    request.skipping.formUnion(newlyFailed)
                    continue
                }
                // No take was recorded: the failure says why, and nothing said about the take applies.
                notices = carried
                if !startCancelled { lastStartFailure = Self.agentStartFailed(error) }
                setPhase(.idle)
                if !startCancelled { showStartFailure(error) }
                endedWithoutATake(request)
                await endHooks()
                return
            }
        }
    }

    /// Calls the hooks' `takeWillStart` for `request`, in a task of its own, once the `takeDidEnd` of the start before
    /// has returned: a stop meanwhile cancels the start, not the hooks, which run to their end. From now on their
    /// `takeDidEnd` is owed. The take, and its restarts, keep the windows they prepared; what they could not do is said.
    private func beginHooks(for request: inout TakeRequest) async {
        guard let hooks else { return }
        hooksBegan = true
        let asked = request
        let ending = endingHooks
        let preparation = await Task {
            await ending?.value
            return await hooks.takeWillStart(asked)
        }.value
        request.includedWindowIDs = preparation.includedWindowIDs
        currentRequest?.includedWindowIDs = preparation.includedWindowIDs
        hookNotices = preparation.notices
        for notice in preparation.notices { addNotice(notice) }
    }

    /// Tells the hooks that `takeID` of `package` records now, once they have heard of the takes before it.
    private func hooksDidStart(package: ProjectPackage, takeID: String, request: TakeRequest) {
        guard let hooks, hooksBegan else { return }
        let previous = startedHooks
        startedHooks = Task {
            await previous?.value
            await hooks.takeDidStart(package: package, takeID: takeID, request: request)
        }
    }

    /// Calls the hooks' `takeDidEnd`, once for their `takeWillStart` and after their `takeDidStart` calls, in a task of
    /// its own: a cancelled start does not cancel it, so Do Not Disturb is turned off all the same.
    private func endHooks() async {
        guard hooksBegan, let hooks else { return }
        hooksBegan = false
        hookNotices = []
        let started = startedHooks
        startedHooks = nil
        let ending = Task {
            await started?.value
            await hooks.takeDidEnd()
        }
        endingHooks = ending
        await ending.value
        if endingHooks == ending { endingHooks = nil }
    }

    private enum AttemptOutcome {
        /// Recording.
        case started
        /// A stop came first; nothing was recorded and nothing is left to release.
        case cancelled
        /// A stop came while starting: it closes the take.
        case handedToStop
        /// The take did not start and its resources are released. `failedOptional`: the kinds of the optional
        /// sources whose own start failed, in track order.
        case failed(any Error, failedOptional: [TrackKind])
    }

    /// Asks for `kind` if it was never asked for, and waits for the answer.
    private func askIfNeverAsked(_ kind: PermissionKind) async {
        guard probe.state(of: kind) == .notDetermined else { return }
        isAskingPermission = true
        _ = await probe.request(kind)
        isAskingPermission = false
    }

    /// Creates a new project, or opens the package of a re-record, and starts recording a take of `request` in it.
    private func attempt(_ request: TakeRequest, granted: Set<PermissionKind>) async -> AttemptOutcome {
        let package: ProjectPackage
        if let target = request.target {
            // The editor's package: the coordinator adds the take to it (`openTake`), and checks that it can.
            package = ProjectPackage(url: target.packageURL)
        } else {
            let folder = environment.projectsFolder
            let (create, prefix, app, now) = (environment.createPackage, environment.projectNamePrefix, environment.app, environment.now())
            do {
                // Creating the package syncs it to disk: off the main thread.
                package = try await Task.detached { try create(folder, prefix, app, now) }.value
            } catch {
                Self.logger.error("Cannot create a project in \(folder.path, privacy: .public): \(String(describing: error), privacy: .public)")
                return .failed(error, failedOptional: [])
            }
        }
        guard !startCancelled else {
            // Stopped while the project was being created: nothing was recorded in it.
            removeIfUnused(package, of: request)
            return .cancelled
        }

        // From here to `take = …` nothing suspends, so a stop either cancelled the start above or finds the take.
        // The camera starts as it looks now: a change while the take starts is sent once it records.
        var request = request
        request.cameraStyle = currentRequest?.cameraStyle ?? request.cameraStyle
        let prepared: PreparedTake
        do {
            prepared = try environment.prepareTake(package, request, granted)
        } catch {
            // Nothing was recorded in the project.
            Self.logger.error("The take cannot be recorded: \(String(describing: error), privacy: .public)")
            removeIfUnused(package, of: request)
            return .failed(error, failedOptional: [])
        }
        switch prepared.load {
        case .ok:
            break
        case .high(let ratio, _), .over(let ratio, _):
            Self.logger.notice("The take uses \(Int((ratio * 100).rounded()), privacy: .public) % of the encoder's budget")
        }
        let recording = prepared.recording
        let kinds = prepared.kinds
        // Both weakly: the coordinator keeps its handler until the take is closed, and in the app it is the
        // recording itself.
        let onAutoStop: @Sendable (TakeRecord, (any Error)?) -> Void = { [weak self, weak recording] _, _ in
            Task { @MainActor in
                guard let recording else { return }
                await self?.diskStopped(recording)
            }
        }
        let starting = Task {
            await recording.setOnAutoStop(onAutoStop)
            return try await recording.start()
        }
        let warnings = Task { [weak self] in
            for await warning in recording.warnings {
                self?.received(warning, from: recording, kinds: kinds)
            }
        }
        take = Take(
            recording: recording, package: package, starting: starting, warnings: warnings, microphoneMeter: prepared.microphoneMeter,
            trackKinds: kinds.sorted { $0.key < $1.key }.map(\.value), target: request.target)
        recordsMicrophone = prepared.microphoneMeter != nil
        environment.termination.takeBegan()
        takePackageChanged()

        Self.logger.notice("Starting a take in \(package.url.path, privacy: .public)")
        do {
            let takeID = try await starting.value
            // A stop that came while starting has the take now, or has already closed it.
            guard stopTask == nil, take?.recording === recording else { return .handedToStop }
            let since = environment.now()
            recordedTime.began(at: since)
            if isPaused { recordedTime.paused(at: since) }
            takeSerial += 1
            setPhase(.recording(since: since))
            saveScript(into: package, target: request.target)
            if let meter = prepared.microphoneMeter { watchForSilence(of: meter, in: recording) }
            // The take refused a style while it started.
            if let style = currentRequest?.cameraStyle, style != request.cameraStyle { sendCameraStyle(style, to: recording) }
            hooksDidStart(package: package, takeID: takeID, request: request)
            return .started
        } catch {
            Self.logger.error("The take could not start: \(String(describing: error), privacy: .public)")
            // Its warnings end with the failed start: every one is heard before the take is let go.
            await warnings.value
            guard stopTask == nil, take?.recording === recording else { return .handedToStop }
            releaseTake()
            let failed = OptionalSourceFallback.failedOptionalKinds(after: error, among: prepared.optional)
            return .failed(error, failedOptional: prepared.optional.map(\.kind).filter(failed.contains))
        }
    }

    // MARK: - Stop

    /// The user's stop (Stop, the shortcut, the menu): the take is saved, and its editor opens if
    /// `RecorderSettings.afterStop`, read now, says so.
    public func stopRecording() {
        let outcome = savingAsTheSettingsSay()
        Task { await stop(outcome) }
    }

    /// Closes the take, if any, and returns once it is closed and its hooks have ended (`takeDidEnd`); a stop
    /// already in progress is waited for, and so is a start still checking permissions, in its hooks'
    /// `takeWillStart` or creating the project, which then gives up, and the hooks' `takeDidEnd` of a start that
    /// ended without a take. A countdown ends at once, without waiting
    /// for the second in progress, and nothing is recorded. A restart still
    /// closing its take ends as this stop: the take is kept and no new one starts. Safe to call at any
    /// time, also while quitting. With `openingEditor` the take is saved and opened; without it (quitting)
    /// it is neither.
    public func stop(openingEditor: Bool) async {
        await stop(openingEditor ? .save(opensEditor: true) : .quit)
    }

    /// Saving the take, opening its editor if `RecorderSettings.afterStop` says so.
    func savingAsTheSettingsSay() -> StopOutcome {
        .save(opensEditor: SettingsStore(defaults: defaults).settings.afterStop == .openEditor)
    }

    func stop(_ outcome: StopOutcome) async {
        if let stopTask {
            if isRestarting { stopDuringRestart = outcome.joined(with: stopDuringRestart) }
            await stopTask.value
            return
        }
        guard let take else {
            switch phase {
            case .countingDown:
                startCancelled = true
                startTask?.cancel()
                await startTask?.value
            case .starting:
                startCancelled = true
                await startTask?.value
            case .idle, .recording, .stopping:
                break
            }
            // A start that ended without a take is idle while its hooks end.
            await endingHooks?.value
            return
        }
        let task = Task { await close(take, as: outcome) }
        stopTask = task
        await task.value
    }

    private func close(_ take: Take, as outcome: StopOutcome) async {
        // Before the phase leaves `.recording`.
        let recorded = recordedTime.elapsed(at: environment.now())
        setPhase(.stopping)
        let closed = await closeAndHear(take)
        await finish(take, closed, as: outcome, recorded: recorded)
    }

    /// Closes the take, hears all its warnings and the answers to the user's requests sent to it (a marker
    /// it wrote counts); does not let it go.
    func closeAndHear(_ take: Take) async -> ClosedTake {
        var closed = ClosedTake()
        // Whichever way the start ends; the start logs its own failure.
        closed.takeID = try? await take.starting.value
        do {
            let record = try await take.recording.stop()
            closed.record = record
            Self.logger.notice("Closed \(record.id, privacy: .public) of \(take.package.url.path, privacy: .public)")
        } catch RecordingError.notRecording {
            closed.opened = false  // its start failed: nothing was recorded
        } catch {
            // The take is closed and marked complete; only part of the closing failed.
            Self.logger.error("The take closed with an error: \(String(describing: error), privacy: .public)")
            closed.error = error
        }
        // Its warnings end once it is closed: every one is heard before the take is let go.
        await take.warnings.value
        // The take refuses what comes once it is closed, so they all return.
        await userRequests?.value
        return closed
    }

    /// Ends the hooks, says how closing went, lets the take go and goes back to idle. A take that recorded
    /// something is the last project and, unless closed to quit, saved for the island with the time it had
    /// `recorded`; its editor opens if `outcome` says so. A re-record's editor is never opened: `rerecordEnded` tells
    /// the take (`.recorded`, its editor coming back whatever `outcome` says), `.quit`, or `.nothing` if nothing was
    /// recorded.
    func finish(_ take: Take, _ closed: ClosedTake, as outcome: StopOutcome, recorded: Duration) async {
        // Before the phase leaves `.stopping`: a quit waits for Do Not Disturb to go off, and no new take starts
        // while it does. The script is in the project before its editor hears of the take.
        await endHooks()
        await scriptWrites?.value
        if let error = closed.error {
            lastCloseError = error
            addNotice(.closedWithError)
        }
        let markers = markersWritten
        endTake()
        stopTask = nil
        guard closed.opened else {
            if take.target != nil { tellRerecordEnded(.nothing) }
            return
        }
        if let identity = PackageIdentity(take.package.url) { recordedPackages.insert(identity) }
        lastProjectURL = take.package.url
        guard case .save(let opensEditor) = outcome else {
            if take.target != nil { tellRerecordEnded(.quit) }
            return
        }
        lastSaved = SavedTake(
            projectURL: take.package.url, duration: recorded, markers: markers,
            trackKinds: closed.record?.tracks.map(\.kind) ?? take.trackKinds, openedEditor: opensEditor || take.target != nil)
        if take.target != nil {
            // A take that was opened has the ID its start returned.
            let takeID = closed.takeID ?? closed.record?.id
            tellRerecordEnded(takeID.map { .recorded(takeID: $0) } ?? .nothing)
        } else if opensEditor {
            openEditor(take.package.url, closed.takeID)
        }
    }

    /// A start of `request` ended without recording anything: a re-record's editor hears `.nothing`.
    private func endedWithoutATake(_ request: TakeRequest) {
        if request.target != nil { tellRerecordEnded(.nothing) }
    }

    /// Writes the script `scriptToSave` gives for `target` into `package`, unless it gives none or an empty one, or the
    /// take is a re-record and the package has a script already; off the main thread and after the writes before it
    /// (whole and atomic: `ProjectPackage.writeScript`). A failure is only logged.
    private func saveScript(into package: ProjectPackage, target: RerecordTarget?) {
        guard let script = scriptToSave(target), !script.isEmpty else { return }
        let previous = scriptWrites
        let logger = Self.logger
        let rerecording = target != nil
        scriptWrites = Task.detached {
            await previous?.value
            // Anything there, a link included, is the project's script (decision 11): the teleprompter's to change.
            var info = stat()
            if rerecording, lstat(package.scriptURL.path, &info) == 0 { return }
            do {
                try package.writeScript(script)
            } catch {
                logger.error("Cannot save the script into \(package.url.path, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// The take stopped by itself because the disk is full: closed like a stop from the menu, unless it was
    /// let go already (a later take is not this call's to stop).
    private func diskStopped(_ recording: any TakeRecording) async {
        guard take?.recording === recording else { return }
        autoStopped = true
        await stop(savingAsTheSettingsSay())
    }

    /// Releases what the take held once it is closed (or failed to start), and goes back to idle.
    private func endTake() {
        releaseTake()
        setPhase(.idle)
    }

    func releaseTake() {
        isPaused = false
        isUserPaused = false
        acceptedUserPause = false
        pendingPauseRequests = 0
        recordsMicrophone = false
        autoStopped = false
        markersWritten = 0
        userRequests = nil
        silenceWatch?.cancel()
        silenceWatch = nil
        recordedTime = RecordedTime()
        take = nil
        environment.termination.takeEnded()
        takePackageChanged()
    }

    /// Removes a project of a start of `request` that recorded nothing in it; never a re-record's, which is the editor's.
    private func removeIfUnused(_ package: ProjectPackage, of request: TakeRequest) {
        guard request.target == nil else { return }
        do {
            try ProjectFolder.removeIfUnused(package)
        } catch {
            Self.logger.error("Cannot remove the unused project \(package.url.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Other actions

    /// Whether a take of this launch recorded something into the package at `url`, also after it was renamed or moved on
    /// its volume: its editor may transcribe it by itself (`AutomaticTranscription`), since nothing of an earlier phase
    /// has to read it as it was.
    public func recordedThisSession(_ url: URL) -> Bool {
        PackageIdentity(url).map(recordedPackages.contains) ?? false
    }

    public func openLastProject() {
        guard let lastProjectURL, hasLastProject else { return }
        openEditor(lastProjectURL, nil)
    }

    /// A project was recovered: it becomes the last project.
    public func noteRecovered(_ url: URL) {
        lastProjectURL = url
    }

    // MARK: - Window

    /// The window being recorded by the take of the project at `projectURL` is now `visibility`
    /// (`LiveCaptureSourceFactory`'s window watcher): hidden, the take says so until it is visible again or in another
    /// Space (a window in another Space is still recorded, and changing Spaces says nothing). Each take has a project of
    /// its own, so what is heard late about one already let go says nothing about the current one; without a take,
    /// nothing.
    public func windowVisibilityChanged(_ visibility: WindowVisibility, inProjectAt projectURL: URL) {
        guard take?.package.url == projectURL else { return }
        switch visibility {
        case .hidden: if !notices.contains(.windowHidden) { addNotice(.windowHidden) }
        case .visible, .otherSpace: notices.removeAll { $0 == .windowHidden }
        }
    }

    // MARK: - Microphone

    /// Every `silenceCheckInterval`, while `recording` is the take, tells `SilenceWatch` how loud `meter`
    /// is and how long the take has recorded: `microphoneSilent` comes once if it hears nothing, and goes
    /// once it hears something.
    private func watchForSilence(of meter: MeteredSource, in recording: any TakeRecording) {
        silenceWatch?.cancel()
        silenceWatch = Task { [weak self] in
            var watch = SilenceWatch()
            while true {
                try? await Task.sleep(for: Self.silenceCheckInterval)
                guard !Task.isCancelled, let self, take?.recording === recording else { return }
                let recorded = recordedTime.elapsed(at: environment.now())
                switch watch.observe(peakDecibels: meter.peakDecibels, recordedSeconds: Double(recorded.components.seconds)) {
                case .listening:
                    break
                case .silent:
                    addNotice(.microphoneSilent)
                case .heard:
                    notices.removeAll { $0 == .microphoneSilent }
                    return
                }
            }
        }
    }

    // MARK: - Helpers

    func setPhase(_ phase: Phase) {
        guard self.phase != phase else { return }
        let wasRecording = isRecording
        self.phase = phase
        if phase == .idle {
            currentRequest = nil
            recordsMicrophone = false
            isAgentTake = false
            agentCountdown = nil
        }
        if wasRecording != isRecording { recordingStateChanged() }
        answerAgentStart()
    }

    /// Answers the agent's `startForAgent` once its take records, with its package, or once the controller is idle
    /// again without it, with why (`lastStartFailure`; none: it was stopped).
    private func answerAgentStart() {
        guard let waiting = agentStart else { return }
        let outcome: AgentStartOutcome
        switch phase {
        case .recording:
            outcome = takePackageURL.map(AgentStartOutcome.recording) ?? .refused(Self.agentStoppedBeforeRecording)
        case .idle:
            outcome = .refused(lastStartFailure ?? Self.agentStoppedBeforeRecording)
        case .countingDown, .starting, .stopping:
            return
        }
        agentStart = nil
        waiting.resume(returning: outcome)
    }

    private func addNotice(_ notice: TakeNotice) {
        guard notices.last != notice else { return }
        notices.append(notice)
        if notices.count > Self.maximumNotices { notices.removeFirst(notices.count - Self.maximumNotices) }
    }

    private func received(_ warning: RecordingWarning, from recording: any TakeRecording, kinds: [String: TrackKind]) {
        // A take already let go says nothing about the current one.
        guard take?.recording === recording else { return }
        Self.logger.notice("Warning: \(String(describing: warning), privacy: .public)")
        let kind: (String) -> TrackKind = { kinds[$0] ?? .display }
        let notice: TakeNotice
        switch warning {
        case .streamInterrupted(let track):
            // That it came back no longer holds.
            notices.removeAll { $0 == .streamResumed(kind(track)) }
            notice = .streamInterrupted(kind(track))
        case .streamRestarted(let track):
            // What it came back from is resolved: the warning goes, and so does the island's icon.
            let resumed = kind(track)
            // The take's only screen paused is `screenPaused`: a display's, or an iPhone's (a window says `trackPaused`).
            let screenResumed = resumed == .display || resumed == .device
            notices.removeAll {
                $0 == .streamInterrupted(resumed) || $0 == .trackPaused(resumed) || (screenResumed && $0 == .screenPaused)
            }
            notice = .streamResumed(resumed)
        case .trackLost(let track):
            notice = .trackLost(kind(track))
            if kind(track) == .microphone { recordsMicrophone = false }
        case .displayPaused(let track):
            // The only screen of a take recorded in Window mode is its window.
            notice = kind(track) == .window ? .trackPaused(.window) : .screenPaused
        case .trackPaused(let track): notice = .trackPaused(kind(track))
        case .writerFailed(let track): notice = .writerFailed(kind(track))
        case .samplesDropped(let track): notice = .samplesDropped(kind(track))
        case .manifestWriteFailed: notice = .manifestWriteFailed
        case .diskLow(let available): notice = .diskLow(availableBytes: available)
        case .stoppedForDiskSpace:
            autoStopped = true  // heard before the take is let go, whoever closes it
            notice = .stoppedForDiskSpace
        case .diskSpaceUnknown: notice = .diskSpaceUnknown
        case .paused(let reason):
            // The menu says so while it lasts; the user's own pause is `isUserPaused`, set when asked for.
            if reason != RecordingCoordinator.userPauseReason { isPaused = true }
            // One `paused` per pause, whatever paused the take.
            recordedTime.paused(at: environment.now())
            return
        case .resumed:
            isPaused = false
            recordedTime.resumed(at: environment.now())
            return
        }
        addNotice(notice)
    }
}

/// How a re-record ended (`RecordingController.rerecordEnded`).
public enum RerecordOutcome: Equatable, Sendable {
    /// The take `takeID` was recorded into the package and saved: the editor comes back and applies it.
    case recorded(takeID: String)
    /// Nothing of the re-record is used: the countdown was cancelled, the permissions opened, the start failed, the island
    /// was closed or cancelled it (`cancelRerecord`; a take its start had opened stays in the package, unused). The editor
    /// comes back as it was.
    case nothing
    /// The take was closed to quit: it is in the package, and nothing is applied.
    case quit
}
