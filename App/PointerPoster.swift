// SPDX-License-Identifier: GPL-3.0-or-later
import AppSupport
import CoreGraphics
import Foundation

/// Moves the real pointer and clicks for an agent (tomas dirigidas, "Puntero"): mouse events posted into the system's
/// stream (`.cghidEventTap`) as a mouse's are, so a take's cursor recorder (`CursorRecorder`, global monitors) sees them as
/// the user's, with the timestamps the system gives them. The pointer goes along `PointerPath`: a step every 8 ms, eased,
/// with a slight arc, the last one on the point. Each runs off the main thread, waiting with `Task.sleep`, and returns
/// once it is done. Without Accessibility the system drops the events without a word: the caller checks it first.
enum PointerPoster {
    /// Where the pointer is now, in global points from the top left of the main display.
    static func location() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    /// Moves the pointer from where it is to `point` in `milliseconds`, or as long as its distance asks
    /// (`PointerPath.autoDuration`) if `nil`. A cancelled task stops where the pointer is.
    @concurrent static func move(to point: CGPoint, milliseconds: Double?) async {
        let from = location()
        let distance = hypot(point.x - from.x, point.y - from.y)
        let steps = PointerPath.plan(
            from: from, to: point, milliseconds: milliseconds ?? PointerPath.autoDuration(distance: distance))
        let start = ContinuousClock.now
        for step in steps {
            do {
                try await Task.sleep(until: start + .seconds(step.at), clock: .continuous)
            } catch {
                return
            }
            post(.mouseMoved, at: step.point)
        }
    }

    /// A click at `point`: the pointer goes there first, unless it is within `PointerPath.arrivedWithin` of it; then the
    /// left button goes down and, `PointerPath.clickHold` later, up, where the pointer is (a move between them would be a
    /// drag).
    @concurrent static func click(at point: CGPoint) async {
        var at = location()
        if hypot(point.x - at.x, point.y - at.y) > PointerPath.arrivedWithin {
            await move(to: point, milliseconds: nil)
            at = point
        }
        post(.leftMouseDown, at: at)
        // Up in every case, cancelled or not: a button left down would drag.
        try? await Task.sleep(for: .seconds(PointerPath.clickHold))
        post(.leftMouseUp, at: at)
    }

    /// One event of the left button's mouse at `point`; a press and its release are each a single click.
    private static func post(_ type: CGEventType, at point: CGPoint) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        else { return }
        if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: 1) }
        event.post(tap: .cghidEventTap)
    }
}
