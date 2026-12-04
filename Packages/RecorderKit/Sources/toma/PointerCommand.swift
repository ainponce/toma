// SPDX-License-Identifier: GPL-3.0-or-later
import ArgumentParser
import Foundation
import ProjectAPI

/// `toma pointer move|click`: the real pointer, moved by the app so the take records it as a person's.
struct PointerCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pointer",
        abstract: "Move Toma's pointer on the screen, or click with it.",
        discussion: """
            Points are in points from the top left of the main display. Needs "Allow agents to move the pointer" in \
            Toma's settings.
            """,
        subcommands: [Move.self, Click.self])

    struct Move: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "move", abstract: "Move the pointer to a point with a smooth curve; returns when it has arrived.")

        @Argument(help: "The x of the point.")
        var x: Double

        @Argument(help: "The y of the point.")
        var y: Double

        @Option(help: "How long the move takes, in milliseconds. By default, as long as its distance asks.")
        var ms: Int?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            if let ms, ms < 0 { throw ValidationError("--ms must not be negative.") }
        }

        func run() async throws {
            let request = ControlRequest(op: .pointerMove, point: ControlPoint(x: x, y: y), durationMs: ms)
            let timeout = Duration.seconds(Double(ms ?? 0) / 1000 + 10)
            AgentCLI.emit(try await AgentCLI.send(request, timeout: timeout), output: output)
        }
    }

    struct Click: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "click", abstract: "Click at a point, moving there first if the pointer is not there.")

        @Argument(help: "The x of the point.")
        var x: Double

        @Argument(help: "The y of the point.")
        var y: Double

        @OptionGroup var output: OutputOptions

        func run() async throws {
            let request = ControlRequest(op: .pointerClick, point: ControlPoint(x: x, y: y))
            AgentCLI.emit(try await AgentCLI.send(request, timeout: .seconds(10)), output: output)
        }
    }
}
