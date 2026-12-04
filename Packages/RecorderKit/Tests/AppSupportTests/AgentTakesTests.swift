// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import ProjectFormat
import Testing

@testable import AppSupport

@Suite struct AgentTakesTests {
    static let main = DisplayInfo(id: 1, frame: Rect(x: 0, y: 0, width: 1000, height: 800), scale: 2, isMain: true, maximumFramesPerSecond: 60)
    static let side = DisplayInfo(id: 2, frame: Rect(x: 1000, y: 0, width: 1000, height: 800), scale: 1, isMain: false, maximumFramesPerSecond: 60)
    static let displays = [main, side]

    static func window(_ id: UInt32, _ owner: String, _ title: String?, x: Double = 100) -> WindowCandidate {
        WindowCandidate(windowID: id, ownerPID: 10, ownerName: owner, title: title, frame: Rect(x: x, y: 100, width: 300, height: 200), layer: 0)
    }
    static let windows = [window(7, "Safari", "Docs"), window(8, "Safari", "Mail box"), window(9, "Xcode", nil, x: 1200)]

    func resolve(_ source: AgentSource = AgentSource()) throws -> ResolvedSource {
        try AgentSourceResolver.resolve(source, displays: Self.displays, windows: Self.windows)
    }

    @Test func nothingIsTheMainDisplay() throws {
        let r = try AgentSourceResolver.resolve(AgentSource(), displays: [Self.side, Self.main], windows: [])
        #expect(r.mode == .display && r.displayID == 1)
    }

    @Test func displayNumbersStartAtOne() throws {
        #expect(try resolve(AgentSource(display: 2)).displayID == 2)
        #expect(throws: AgentTakeError.self) { try resolve(AgentSource(display: 0)) }
        #expect(throws: AgentTakeError.self) { try resolve(AgentSource(display: 3)) }
    }

    @Test func areaGoesOnTheDisplayWithItsCenter() throws {
        let r = try resolve(AgentSource(area: CGRect(x: 700, y: 100, width: 400, height: 200)))
        #expect(r.mode == .area && r.displayID == 1)
        #expect(r.area?.rect == Rect(x: 700, y: 100, width: 300, height: 200))
        let other = try resolve(AgentSource(area: CGRect(x: 1500, y: 100, width: 100, height: 100)))
        #expect(other.displayID == 2 && other.area?.displayID == 2)
    }

    @Test func areaTooSmallOrOffScreenOrOnTheWrongDisplay() {
        #expect(throws: AgentTakeError.self) { try resolve(AgentSource(area: CGRect(x: 10, y: 10, width: 63, height: 200))) }
        #expect(throws: AgentTakeError.self) { try resolve(AgentSource(area: CGRect(x: 960, y: 10, width: 100, height: 200))) }
        #expect(throws: AgentTakeError.self) { try resolve(AgentSource(area: CGRect(x: 5000, y: 0, width: 100, height: 100))) }
        #expect(throws: AgentTakeError.self) { try resolve(AgentSource(area: CGRect(x: 10, y: 10, width: 100, height: 100), display: 2)) }
        #expect(throws: AgentTakeError.self) {
            try resolve(AgentSource(area: CGRect(x: 10, y: 10, width: 100, height: 100), window: "Safari"))
        }
    }

    @Test func windowByIdAppAndTitle() throws {
        #expect(try resolve(AgentSource(window: "9")).window?.windowID == 9)
        #expect(try resolve(AgentSource(window: "9")).displayID == 2)
        #expect(try resolve(AgentSource(window: "safari")).window?.windowID == 7)
        #expect(try resolve(AgentSource(window: "SAFARI/mail")).window?.windowID == 8)
        #expect(try resolve(AgentSource(window: "safari")).mode == .window)
        #expect(throws: AgentTakeError.self) { try resolve(AgentSource(window: "404")) }
        #expect(throws: AgentTakeError.self) { try resolve(AgentSource(window: "Notes")) }
        #expect(throws: AgentTakeError.self) { try resolve(AgentSource(window: "Safari/nothing")) }
    }

    @Test func cueWaitBranches() {
        let rec = RecordingController.Phase.recording(since: Date())
        #expect(CueWait.decide(cueWord: nil, word: 0, phase: rec, problem: nil) == .fail("The script has no such cue."))
        #expect(CueWait.decide(cueWord: 3, word: 9, phase: .idle, problem: nil) == .fail("No take is recording."))
        #expect(CueWait.decide(cueWord: 3, word: 3, phase: .stopping, problem: nil) == .reached)
        if case .fail = CueWait.decide(cueWord: 3, word: 2, phase: .stopping, problem: nil) {} else { Issue.record("expected fail") }
        #expect(CueWait.decide(cueWord: 3, word: 0, phase: rec, problem: "no mic") == .fail("The voice isn't following: no mic."))
        #expect(CueWait.decide(cueWord: 3, word: 3, phase: rec, problem: nil) == .reached)
        #expect(CueWait.decide(cueWord: 3, word: 2, phase: rec, problem: nil) == .wait)
    }

    @Test func holdExpires() {
        var hold = TeleprompterHold()
        let t = Date(timeIntervalSince1970: 1000)
        #expect(!hold.isHeld(at: t))
        hold.held(since: t)
        #expect(hold.isHeld(at: t.addingTimeInterval(59.9)))
        #expect(!hold.isHeld(at: t.addingTimeInterval(60)))
        hold.held(since: t)
        hold.release()
        #expect(!hold.isHeld(at: t))
        #expect(TeleprompterHold.limit == 60)
    }

    @Test func autoDurationEdges() {
        #expect(PointerPath.autoDuration(distance: 0) == 380)
        #expect(PointerPath.autoDuration(distance: 100) == 380)
        #expect(abs(PointerPath.autoDuration(distance: 500) - 570) < 1e-9)
        #expect(PointerPath.autoDuration(distance: 5000) == 1150)
    }

    @Test func pathStartsNearEndsExactlyAndStaysBounded() {
        let from = CGPoint(x: 100, y: 100), to = CGPoint(x: 900, y: 500)
        let steps = PointerPath.plan(from: from, to: to, milliseconds: 600)
        #expect(steps.last == PointerStep(at: 0.6, point: to))
        #expect(steps.count == 75)
        #expect(hypot(steps[0].point.x - from.x, steps[0].point.y - from.y) < 5)
        for (a, b) in zip(steps, steps.dropFirst()) {
            #expect(b.at > a.at)
            #expect(abs((b.at - a.at) - 0.008) < 1e-9)
        }
        // Distance of each point to the straight line stays under the arc's top.
        let length = hypot(to.x - from.x, to.y - from.y)
        for step in steps {
            let cross = abs((to.x - from.x) * (from.y - step.point.y) - (from.x - step.point.x) * (to.y - from.y)) / length
            #expect(cross <= 24 + 1e-6)
        }
    }

    @Test func shortMoveIsOneStep() {
        let p = CGPoint(x: 5, y: 5)
        #expect(PointerPath.plan(from: p, to: CGPoint(x: 5.5, y: 5), milliseconds: 400).count == 1)
        #expect(PointerPath.clickHold == 0.09 && PointerPath.arrivedWithin == 2.0)
    }
}
