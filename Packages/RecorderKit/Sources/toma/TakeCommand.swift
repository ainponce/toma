// SPDX-License-Identifier: GPL-3.0-or-later
import ArgumentParser
import Foundation
import ProjectAPI

/// `toma take start|stop|status|wait`: a take driven from outside (tomas dirigidas).
struct TakeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "take",
        abstract: "Start, stop and follow a take in Toma.",
        discussion: "Needs Toma open, and a version of it that has agent takes.",
        subcommands: [Start.self, Stop.self, Status.self, Wait.self])

    struct Start: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "start",
            abstract: "Start a take; returns once it is recording.",
            discussion: """
                Without options, the main display. --area is x,y,w,h in points from the top left of the main display. \
                --area can go with --display, not with --window. --window is an id, or app or app/title.
                """)

        @Option(help: "An area to record: x,y,w,h.")
        var area: String?

        @Option(help: "A display to record: 1 is the main one.")
        var display: Int?

        @Option(help: "A window to record: its id, or app or app/title.")
        var window: String?

        @Flag(help: "Start without the countdown.")
        var noCountdown = false

        @OptionGroup var output: OutputOptions

        func validate() throws {
            if let area { _ = try Self.rect(area) }
            if window != nil, area != nil || display != nil {
                throw ValidationError("--window cannot go with --area or --display.")
            }
            if let display, display < 1 { throw ValidationError("--display starts at 1.") }
        }

        /// `x,y,w,h` as a rectangle.
        static func rect(_ text: String) throws -> ControlRect {
            let numbers = text.split(separator: ",", omittingEmptySubsequences: false)
                .map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.count == 4, let x = numbers[0], let y = numbers[1], let w = numbers[2], let h = numbers[3],
                [x, y, w, h].allSatisfy(\.isFinite), w > 0, h > 0
            else { throw ValidationError("--area is four numbers, x,y,w,h, with a width and a height above 0.") }
            return ControlRect(x: x, y: y, width: w, height: h)
        }

        func run() async throws {
            let source = try TakeSource(area: area.map(Self.rect), display: display, window: window)
            let request = ControlRequest(
                op: .takeStart, source: area == nil && display == nil && window == nil ? nil : source,
                countdown: noCountdown ? false : nil)
            AgentCLI.emit(try await AgentCLI.send(request, timeout: .seconds(90)), output: output)
        }
    }

    struct Stop: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "stop",
            abstract: "Stop the take and print its package's path.",
            discussion: "Without --open-editor the editor does not open, so `toma edit` can go straight to the package.")

        @Flag(help: "Open the editor on the take.")
        var openEditor = false

        @OptionGroup var output: OutputOptions

        func run() async throws {
            let response = try await AgentCLI.send(
                ControlRequest(op: .takeStop, openEditor: openEditor ? true : nil), timeout: .seconds(120))
            guard let project = response.project else {
                throw APIError(.refused, "Toma stopped the take but did not say where its package is.")
            }
            output.emit(Stopped(project: project), text: \.project)
        }

        struct Stopped: Encodable {
            var project: String
        }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "status",
            abstract: "Say where the take is: its phase, time, package, hold and the voice.",
            discussion: "With --json, one document with every key.")

        @OptionGroup var output: OutputOptions

        func run() async throws {
            let response = try await AgentCLI.send(ControlRequest(op: .takeStatus), timeout: .seconds(10))
            guard let status = response.status else {
                throw APIError(.refused, "Toma did not say where the take is.")
            }
            output.emit(status, text: Self.text)
        }

        /// A line a field.
        static func text(_ status: AgentStatus) -> String {
            var lines = ["phase: \(status.phase)"]
            if let countdown = status.countdown { lines.append("countdown: \(countdown)") }
            if let elapsed = status.elapsed { lines.append("elapsed: \(CLIOutput.number(elapsed))") }
            if let project = status.project { lines.append("project: \(project)") }
            lines.append("held: \(status.held)")
            let voice = status.voice
            lines.append("voice following: \(voice.following)")
            if let language = voice.language { lines.append("voice language: \(language)") }
            lines.append("voice word: \(voice.word) of \(voice.words)")
            if let cue = voice.lastCue { lines.append("last cue: \(cue)") }
            if let cue = voice.nextCue { lines.append("next cue: \(cue)") }
            if let problem = voice.problem { lines.append("voice problem: \(problem)") }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    struct Wait: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "wait",
            abstract: "Wait until the voice reaches a cue; returns at once if it already has.",
            discussion: """
                [[end]], after the last word, is reached when it is said. Exits with 1 and says why when the time runs \
                out, the voice does not follow, or the cue is not in the script.
                """)

        @Option(help: "The cue's name, without the brackets.")
        var cue: String

        @Option(help: "How long to wait, in seconds.")
        var timeout: Double = 180

        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard timeout.isFinite, timeout > 0 else { throw ValidationError("--timeout is a number of seconds above 0.") }
            guard !cue.isEmpty else { throw ValidationError("--cue needs a name.") }
        }

        func run() async throws {
            let request = ControlRequest(op: .takeWait, cue: cue, timeout: timeout)
            let response = try await AgentCLI.send(request, timeout: AgentCLI.seconds(timeout + 5))
            AgentCLI.emit(response, output: output)
        }
    }
}
