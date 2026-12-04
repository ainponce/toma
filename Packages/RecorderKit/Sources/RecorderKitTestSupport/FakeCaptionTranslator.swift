// SPDX-License-Identifier: GPL-3.0-or-later
import Synchronization
import Transcription

/// A `CaptionTranslator` for tests: no models, no network. It answers the status it was given and translates each text
/// with `translate` (by default `[en] ` before it), in order, and records what it was asked.
public final class FakeCaptionTranslator: CaptionTranslator {
    public struct Call: Equatable, Sendable {
        public var texts: [String]
        public var from: String
        public var to: String
    }

    private let pair: TranslationPairStatus
    private let transform: @Sendable (String) -> String
    private let recorded = Mutex<[Call]>([])

    public init(
        status: TranslationPairStatus = .installed, translate: @escaping @Sendable (String) -> String = { "[en] " + $0 }
    ) {
        self.pair = status
        self.transform = translate
    }

    /// The `translate` calls, in order.
    public var calls: [Call] { recorded.withLock { $0 } }

    public func status(from: String, to: String) async -> TranslationPairStatus { pair }

    public func translate(_ texts: [String], from: String, to: String) async throws -> [String] {
        recorded.withLock { $0.append(Call(texts: texts, from: from, to: to)) }
        guard pair == .installed else { throw CaptionTranslationError.notInstalled(from: from, to: to) }
        return texts.map(transform)
    }
}
