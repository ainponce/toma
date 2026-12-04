// SPDX-License-Identifier: GPL-3.0-or-later
import AppSupport
import Observation
import SwiftUI

/// "Allow Agents to Move the Pointer" (`RecorderSettings.allowsAgentPointer`, tomas dirigidas), with Accessibility as macOS
/// says now: an agent moves the real pointer and clicks over the control socket (`toma pointer`) only with both, since any
/// process of the user can reach the socket. Off by default. Turning it on is where Accessibility is asked for, as "Follow
/// Keyboard Focus" does (`KeyboardFocusSetting`): the system's prompt if it was never asked for, System Settings after
/// that. The app reads the saved value at every request.
@MainActor @Observable
final class AgentPointerSetting {
    private(set) var isOn: Bool
    /// Read when the settings window opens, becomes key and after asking.
    private(set) var accessibility: PermissionState

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let probe: any PermissionProbe

    init(store: SettingsStore, probe: any PermissionProbe) {
        self.store = store
        self.probe = probe
        isOn = store.settings.allowsAgentPointer
        accessibility = probe.state(of: .accessibility)
    }

    /// Saved at once; turned on with Accessibility never asked for, the system's prompt.
    func set(_ isOn: Bool) {
        self.isOn = isOn
        var settings = store.settings
        settings.allowsAgentPointer = isOn
        store.settings = settings
        refresh()
        if isOn, accessibility == .notDetermined { ask() }
    }

    /// On and Accessibility not allowed: the system's prompt if it was never asked for, System Settings after that
    /// (asked again first, in case macOS forgot Toma; `PermissionSettingsOpener`).
    func allow() {
        switch PermissionAction(for: accessibility) {
        case nil: break
        case .prompt: ask()
        case .openSettings:
            Task {
                await PermissionSettingsOpener.live(probe: probe).open(.accessibility)
                refresh()
            }
        }
    }

    func refresh() {
        let state = probe.state(of: .accessibility)
        if accessibility != state { accessibility = state }
    }

    private func ask() {
        Task {
            _ = await probe.request(.accessibility)
            refresh()
        }
    }
}

/// Settings ▸ Recording's "Allow Agents to Move the Pointer" with what it is for, and under it, while Accessibility is not
/// allowed, the permission's row (agents cannot move the pointer until it is).
struct AgentPointerRows: View {
    let setting: AgentPointerSetting

    var body: some View {
        Toggle(isOn: Binding(get: { setting.isOn }, set: { setting.set($0) })) {
            Text(
                "Allow Agents to Move the Pointer",
                comment: "A setting: other apps, such as an AI agent, may move the pointer and click through Toma")
            Text(
                "Other apps, like an AI agent, can move the pointer and click through Toma while it records, so the clicks and the zoom look like yours. Needs Accessibility permission.",
                comment: "Under the setting that lets agents move the pointer")
        }
        if setting.isOn, setting.accessibility != .granted {
            AccessibilityPermissionRow(state: setting.accessibility) { setting.allow() }
        }
    }
}

/// The Accessibility permission's row under a setting that needs it: the permissions window's words, its name, its state,
/// and Allow… the first time or System Settings after.
struct AccessibilityPermissionRow: View {
    let state: PermissionState
    let allow: () -> Void

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if state == .denied {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                }
                Button(action: allow) {
                    if PermissionAction(for: state) == .prompt {
                        Text("Allow…")
                    } else {
                        Text("Open System Settings")
                    }
                }
            }
        } label: {
            Text("Accessibility")
            if state == .denied {
                Text("Not allowed", comment: "The state of a permission")
            } else {
                Text("Not requested yet", comment: "The state of a permission that was never asked for")
            }
        }
    }
}
