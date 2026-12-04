// SPDX-License-Identifier: GPL-3.0-or-later
import ArgumentParser
import Foundation
import NaturalLanguage
import ProjectAPI

/// What the commands that drive the app (`toma script`, `toma take`, `toma pointer`) share: the request to the app, the
/// answers they print and the language of a script.
enum AgentCLI {
    /// The app's answer to `request`, waited for `timeout` at most.
    static func send(_ request: ControlRequest, timeout: Duration) async throws -> ControlResponse {
        try await AgentControl.send(request, environment: CLI.environment, timeout: timeout)
    }

    /// `seconds` as a `Duration`.
    static func seconds(_ value: Double) -> Duration {
        .milliseconds(Int((max(0, value) * 1000).rounded()))
    }

    /// The `{"done": true}` of a command with nothing else to say (`warning` when the app gave one).
    struct Done: Encodable {
        var done = true
        var warning: String?
    }

    /// What `--json` prints for a command that changed something: the take's status when the app gave it, `Done`
    /// otherwise.
    static func emit(_ response: ControlResponse, output: OutputOptions) {
        if !output.json { return }
        if let status = response.status {
            Terminal.out(CLIOutput.json(status))
        } else {
            Terminal.out(CLIOutput.json(Done(warning: response.warning)))
        }
    }

    /// `script` without its cues (`[[name]]`), as the voice says it.
    static func withoutCues(_ script: String) -> String {
        script.replacingOccurrences(of: #"\[\[[^\]\n]*\]\]"#, with: " ", options: .regularExpression)
    }

    /// The language of `script` as a BCP-47 code (`en`), or `nil` when it is not clear.
    static func detectLanguage(of script: String) -> String? {
        let text = withoutCues(script).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.6 else { return nil }
        return best.key.rawValue
    }
}
