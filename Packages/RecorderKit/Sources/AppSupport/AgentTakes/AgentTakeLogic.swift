// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// What `take wait` does on each check.
public enum CueWait {
    public enum Decision: Equatable, Sendable {
        case reached
        case wait
        case fail(String)
    }

    /// `cueWord`: the word index of the cue, `nil` if the script has no such cue. `word`: where the voice is.
    public static func decide(cueWord: Int?, word: Int, phase: RecordingController.Phase, problem: String?) -> Decision {
        guard let cueWord else { return .fail("The script has no such cue.") }
        switch phase {
        case .idle:
            return .fail("No take is recording.")
        case .stopping:
            return word >= cueWord ? .reached : .fail("The take ended before the cue.")
        case .countingDown, .starting, .recording:
            if case .recording = phase, let problem {
                return .fail("The voice isn't following: \(problem).")
            }
            return word >= cueWord ? .reached : .wait
        }
    }
}

/// The teleprompter held by an agent: it lets go by itself after `limit`.
public struct TeleprompterHold: Sendable, Equatable {
    public static let limit: TimeInterval = 60

    private var since: Date?

    public init() {}

    public mutating func held(since date: Date) { since = date }
    public mutating func release() { since = nil }

    public func isHeld(at date: Date) -> Bool {
        guard let since else { return false }
        return date.timeIntervalSince(since) < Self.limit
    }
}

public struct PointerStep: Sendable, Equatable {
    /// Seconds from the start.
    public var at: Double
    public var point: CGPoint

    public init(at: Double, point: CGPoint) {
        self.at = at
        self.point = point
    }
}

/// A human-like path for the pointer.
public enum PointerPath {
    /// Seconds a click holds the button down.
    public static let clickHold = 0.09
    /// Points from the target within which the pointer has arrived.
    public static let arrivedWithin = 2.0
    /// Seconds between steps.
    public static let stepInterval = 0.008

    /// Milliseconds.
    public static func autoDuration(distance: Double) -> Double {
        min(1150, max(380, 260 + distance * 0.62))
    }

    public static func plan(from: CGPoint, to: CGPoint, milliseconds: Double, bend: Double = 1) -> [PointerStep] {
        let dx = to.x - from.x, dy = to.y - from.y
        let distance = (dx * dx + dy * dy).squareRoot()
        let total = milliseconds / 1000
        guard distance >= 1, total > 0 else { return [PointerStep(at: max(total, 0), point: to)] }
        let count = max(1, Int((total / stepInterval).rounded()))
        // Unit perpendicular to the way, and the arc's height.
        let px = -dy / distance, py = dx / distance
        let arc = bend * min(0.06 * distance, 24)
        var steps: [PointerStep] = []
        steps.reserveCapacity(count)
        for index in 1..<count {
            let t = Double(index) / Double(count)
            let s = 10 * t * t * t - 15 * t * t * t * t + 6 * t * t * t * t * t
            let offset = arc * sin(Double.pi * t)
            steps.append(PointerStep(
                at: Double(index) * stepInterval,
                point: CGPoint(x: from.x + dx * s + px * offset, y: from.y + dy * s + py * offset)))
        }
        steps.append(PointerStep(at: total, point: to))
        return steps
    }
}
