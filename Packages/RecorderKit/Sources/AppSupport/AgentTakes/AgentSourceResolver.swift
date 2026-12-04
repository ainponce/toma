// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import ProjectFormat

/// What an agent asked to record, before it is matched with the displays and windows there are.
public struct AgentSource: Sendable, Equatable {
    /// In global points, origin at the top left of the main display.
    public var area: CGRect?
    /// The display's number, from 1, in the order of `displays`.
    public var display: Int?
    /// A `CGWindowID` (digits only) or `app[/title]`.
    public var window: String?

    public init(area: CGRect? = nil, display: Int? = nil, window: String? = nil) {
        self.area = area
        self.display = display
        self.window = window
    }
}

public enum AgentTakeError: Error, Equatable, Sendable {
    case invalid(String)
}

/// What `AgentSourceResolver` chose: everything needed to build a `CaptureSelection`.
public struct ResolvedSource: Sendable, Equatable {
    public var mode: CaptureMode
    /// The display to record (`CaptureSelection.displayIDs`): the chosen one, the one of the area, the one with
    /// most of the window, or the main one.
    public var displayID: UInt32
    /// Set in `.area` mode, already clipped to its display.
    public var area: AreaChoice?
    /// Set in `.window` mode: the window, for `windowID` and `windowOwner` (its app's name; the caller adds the bundle ID).
    public var window: WindowCandidate?

    public init(mode: CaptureMode, displayID: UInt32, area: AreaChoice? = nil, window: WindowCandidate? = nil) {
        self.mode = mode
        self.displayID = displayID
        self.area = area
        self.window = window
    }
}

public enum AgentSourceResolver {
    /// The source an agent asked for, matched with the displays and windows there are. Nothing asked for: the main display.
    public static func resolve(
        _ source: AgentSource, displays: [DisplayInfo], windows: [WindowCandidate]
    ) throws(AgentTakeError) -> ResolvedSource {
        guard let main = displays.first(where: \.isMain) ?? displays.first else {
            throw .invalid("There is no display to record.")
        }
        if source.area != nil, source.window != nil {
            throw .invalid("Choose an area or a window, not both.")
        }
        var chosen: DisplayInfo?
        if let number = source.display {
            guard displays.indices.contains(number - 1) else {
                throw .invalid("Display \(number) doesn't exist: there are \(displays.count).")
            }
            chosen = displays[number - 1]
        }
        if let area = source.area {
            let standard = area.standardized
            let center = CGPoint(x: standard.midX, y: standard.midY)
            let target: DisplayInfo
            if let chosen {
                guard frame(chosen).contains(center) else {
                    throw .invalid("The area's center isn't on display \(source.display ?? 0).")
                }
                target = chosen
            } else {
                guard let found = displays.first(where: { frame($0).contains(center) }) else {
                    throw .invalid("The area's center isn't on any display.")
                }
                target = found
            }
            let clipped = standard.intersection(frame(target))
            guard !clipped.isNull, clipped.width >= AreaDrag.minimumSide, clipped.height >= AreaDrag.minimumSide else {
                throw .invalid("The area is too small once clipped to its display: each side needs \(Int(AreaDrag.minimumSide)) points at least.")
            }
            let rect = Rect(x: clipped.minX, y: clipped.minY, width: clipped.width, height: clipped.height)
            return ResolvedSource(mode: .area, displayID: target.id, area: AreaChoice(displayID: target.id, rect: rect))
        }
        if let query = source.window {
            let window = try findWindow(query, in: windows)
            let center = CGPoint(x: window.frame.x + window.frame.width / 2, y: window.frame.y + window.frame.height / 2)
            let home = displays.first(where: { frame($0).contains(center) }) ?? main
            return ResolvedSource(mode: .window, displayID: home.id, window: window)
        }
        return ResolvedSource(mode: .display, displayID: (chosen ?? main).id)
    }

    private static func frame(_ display: DisplayInfo) -> CGRect {
        CGRect(x: display.frame.x, y: display.frame.y, width: display.frame.width, height: display.frame.height)
    }

    private static func findWindow(_ query: String, in windows: [WindowCandidate]) throws(AgentTakeError) -> WindowCandidate {
        let text = query.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty, text.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
            guard let id = UInt32(text), let found = windows.first(where: { $0.windowID == id }) else {
                throw .invalid("There is no window with the number \(text).")
            }
            return found
        }
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let app = parts.first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let title = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : nil
        guard !app.isEmpty else { throw .invalid("The window needs a number or an app name.") }
        let found = windows.first { window in
            guard window.ownerName.caseInsensitiveCompare(app) == .orderedSame else { return false }
            guard let title, !title.isEmpty else { return true }
            return window.title?.localizedCaseInsensitiveContains(title) ?? false
        }
        guard let found else {
            throw .invalid(title.map { "No window of \(app) has \"\($0)\" in its title." } ?? "No window of \(app) is open.")
        }
        return found
    }
}
