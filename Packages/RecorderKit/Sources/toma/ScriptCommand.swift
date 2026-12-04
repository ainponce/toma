// SPDX-License-Identifier: GPL-3.0-or-later
import ArgumentParser
import Foundation
import ProjectAPI

/// `toma script set|hold|release`: the teleprompter's script, for an agent that drives the app (tomas dirigidas).
struct ScriptCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "script",
        abstract: "Load a script into Toma's teleprompter, or hold and release it.",
        discussion: "Needs Toma open, and a version of it that has agent takes.",
        subcommands: [Set.self, Hold.self, Release.self])

    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "set",
            abstract: "Load a script into the teleprompter and make the voice follow it.",
            discussion: """
                The marks [[name]] are not shown: they are cues, which `toma take wait --cue name` waits for. Without \
                --language, the language is detected from the script; if it is not clear, the app uses its own.
                """)

        @Argument(help: "A file with the script; - reads standard input.")
        var file: String

        @Option(help: "The voice's language, for example en or es-AR.")
        var language: String?

        @OptionGroup var output: OutputOptions

        func run() async throws {
            let script = try input()
            guard !AgentCLI.withoutCues(script).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw APIError(.invalidCommand, "the script is empty")
            }
            let detected = AgentCLI.detectLanguage(of: script).map {
                ScriptLanguage.regional(detected: $0, preferred: Locale.preferredLanguages)
            }
            let request = ControlRequest(op: .scriptSet, script: script, language: language ?? detected)
            let response = try await AgentCLI.send(request, timeout: .seconds(30))
            if let warning = response.warning { Terminal.error("warning: \(warning)") }
            AgentCLI.emit(response, output: output)
        }

        private func input() throws -> String {
            let data: Data
            if file == "-" {
                data = FileHandle.standardInput.readDataToEndOfFile()
            } else {
                let url = URL(fileURLWithPath: file, relativeTo: CLI.workingDirectory)
                guard let read = try? Data(contentsOf: url) else {
                    throw APIError(.invalidCommand, "the file \(url.path) cannot be read")
                }
                data = read
            }
            return String(decoding: data, as: UTF8.self)
        }
    }

    struct Hold: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "hold",
            abstract: "Hold the teleprompter at the line it is on: it shows \"Hold on…\" and goes no further.",
            discussion: "The voice keeps listening. It lets go by itself when the take ends or after 60 seconds.")

        @OptionGroup var output: OutputOptions

        func run() async throws {
            AgentCLI.emit(try await AgentCLI.send(ControlRequest(op: .scriptHold), timeout: .seconds(10)), output: output)
        }
    }

    struct Release: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "release", abstract: "Let the teleprompter go on after a hold.")

        @OptionGroup var output: OutputOptions

        func run() async throws {
            AgentCLI.emit(try await AgentCLI.send(ControlRequest(op: .scriptRelease), timeout: .seconds(10)), output: output)
        }
    }
}
