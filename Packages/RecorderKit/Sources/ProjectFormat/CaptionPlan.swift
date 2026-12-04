// SPDX-License-Identifier: GPL-3.0-or-later

/// The captions drawn from the transcription (phase 2 design §5.2): whether they show and how they look, and from
/// version 6, the language they are in when it is not the one spoken (subtítulos traducidos design).
/// `EditDocument.captions`; a value that is not one of these makes the document invalid, not newer.
public struct CaptionPlan: Codable, Equatable, Sendable {
    public var show: Bool
    public var style: CaptionStyle
    /// The captions in another language than the transcript's, from version 6: `nil`, the legacy, draws them from the
    /// transcript's words and is left out of the JSON.
    public var translation: CaptionTranslation?

    /// What a document of phase 1 has once migrated, and a new one: hidden, in the default style, in the language spoken.
    public static let legacy = CaptionPlan(show: false, style: .default)

    public init(show: Bool, style: CaptionStyle, translation: CaptionTranslation? = nil) {
        self.show = show
        self.style = style
        self.translation = translation
    }
}

/// The captions in another language (subtítulos traducidos design): `CaptionPlan.translation`, from version 6. A layer
/// over the transcript, which stays in the language spoken: each segment is a stretch of a take's source with its text
/// already translated, so the edits that follow move it as they move the words (`TimeMap.outputRange(ofSource:take:)`).
/// Its rules beyond the decoding are `DocumentRules`'.
public struct CaptionTranslation: Codable, Equatable, Sendable {
    /// The transcript's language when it was translated, as BCP 47 (`es-MX`).
    public var from: String
    /// The captions' language, as BCP 47 (`en`).
    public var language: String
    /// Up to `segmentLimit`; within a take, in the order of their `start` and never overlapping.
    public var segments: [TranslatedSegment]

    /// The most segments a translation has: more is a `DocumentProblem`.
    public static let segmentLimit = 20_000

    public init(from: String, language: String, segments: [TranslatedSegment]) {
        self.from = from
        self.language = language
        self.segments = segments
    }
}

/// A stretch of a take's source, `[start, end)`, and its text in the captions' language.
public struct TranslatedSegment: Codable, Equatable, Sendable {
    /// A take of the transcript.
    public var take: String
    public var start: HostTime
    /// Excluded.
    public var end: HostTime
    /// 1 to `textLimit` characters (`String.count`).
    public var text: String
    public var by: TranslationSource

    /// The longest text of a segment, in characters (`String.count`): a longer one is a `DocumentProblem`.
    public static let textLimit = 2000

    public init(take: String, start: HostTime, end: HostTime, text: String, by: TranslationSource) {
        self.take = take
        self.start = start
        self.end = end
        self.text = text
        self.by = by
    }
}

/// Where a segment's text comes from: the translation the script gave, or the Mac's. A closed list, new in version 6.
public enum TranslationSource: String, Codable, Sendable, CaseIterable {
    case script, device
}

/// How the captions look. The look of each preset is defined in code (`captionStyle-1`).
public struct CaptionStyle: Codable, Equatable, Sendable {
    public var preset: CaptionPreset
    public var size: OverlaySize
    public var position: CaptionPosition
    public var uppercase: Bool
    /// Whether the word being spoken is drawn in `highlightColor`.
    public var highlight: Bool
    /// sRGB from 0 to 1, written to the output as it is, like the background's colours.
    public var highlightColor: RGBA

    /// Bold, medium, at the bottom, as written, with the spoken word in yellow (#FFD60A).
    public static let `default` = CaptionStyle(
        preset: .bold, size: .medium, position: .bottom, uppercase: false, highlight: true,
        highlightColor: RGBA(1, 214.0 / 255, 10.0 / 255, 1))

    public init(
        preset: CaptionPreset, size: OverlaySize, position: CaptionPosition, uppercase: Bool, highlight: Bool, highlightColor: RGBA
    ) {
        self.preset = preset
        self.size = size
        self.position = position
        self.uppercase = uppercase
        self.highlight = highlight
        self.highlightColor = highlightColor
    }
}

public enum CaptionPreset: String, Codable, Sendable, CaseIterable {
    case classic
    /// "Destacado" in Spanish (plan decision 6).
    case bold
    case minimal
}

/// The size of what is drawn over the output: the captions' (`CaptionStyle.size`) and the keys' (`KeyOverlayPlan.size`).
public enum OverlaySize: String, Codable, Sendable, CaseIterable {
    case small, medium, large
}

public enum CaptionPosition: String, Codable, Sendable, CaseIterable {
    case bottom, top
}
