// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Translation

/// Whether this Mac translates one language into another.
public enum TranslationPairStatus: Equatable, Sendable {
    /// Both languages' models are on this Mac: it translates now.
    case installed
    /// The system translates the pair once the user downloads its languages (System Settings, or the system's own sheet).
    case downloadable
    /// No translation of the pair on this Mac, or the Mac cannot translate (macOS 15).
    case unsupported
}

/// Translates the texts of captions. Never downloads a language: only the user's own download does.
public protocol CaptionTranslator: Sendable {
    func status(from: String, to: String) async -> TranslationPairStatus
    /// Same count and order as `texts`. Never downloads a language.
    /// - Throws: `CaptionTranslationError` when the pair is not installed or the system fails.
    func translate(_ texts: [String], from: String, to: String) async throws -> [String]
}

public enum CaptionTranslationError: Error, Equatable, Sendable {
    /// The pair is not installed on this Mac (`translate` never downloads).
    case notInstalled(from: String, to: String)
    /// The system answered something else than one translation per text, or failed.
    case failed(String)
}

/// Apple's Translation framework, on-device. Needs macOS 26 for `TranslationSession(installedSource:target:)`, which runs
/// without a window (from a command-line process too); the framework is weakly linked, so Toma still opens on macOS 15.
///
/// No automated test: it needs the models on the Mac. Manual check: with es and en installed, build a small executable
/// over this target that calls `SystemCaptionTranslator().translate(["Hola, esto es una prueba."], from: "es", to: "en")`
/// and expect the English sentence back in about a second, with no sheet and no download.
@available(macOS 26, *)
public struct SystemCaptionTranslator: CaptionTranslator {
    public init() {}

    /// How a translation is made. From macOS 26.4 the Mac installs a pair per strategy, and `LanguageAvailability()` and
    /// `TranslationSession(installedSource:target:)` ask for the default one: a pair whose only installed model is the
    /// other strategy's is `supported` there and throws `notInstalled` (seen on macOS 26.7 for es to en). So each is asked.
    private enum Flavor: CaseIterable {
        case standard, highFidelity, lowLatency
    }

    private func availability(_ flavor: Flavor, _ source: Locale.Language, _ target: Locale.Language) async
        -> LanguageAvailability.Status?
    {
        switch flavor {
        case .standard: return await LanguageAvailability().status(from: source, to: target)
        case .highFidelity:
            guard #available(macOS 26.4, *) else { return nil }
            return await LanguageAvailability(preferredStrategy: .highFidelity).status(from: source, to: target)
        case .lowLatency:
            guard #available(macOS 26.4, *) else { return nil }
            return await LanguageAvailability(preferredStrategy: .lowLatency).status(from: source, to: target)
        }
    }

    private func session(_ flavor: Flavor, _ source: Locale.Language, _ target: Locale.Language) -> TranslationSession {
        switch flavor {
        case .standard: return TranslationSession(installedSource: source, target: target)
        case .highFidelity:
            if #available(macOS 26.4, *) {
                return TranslationSession(installedSource: source, target: target, preferredStrategy: .highFidelity)
            }
            return TranslationSession(installedSource: source, target: target)
        case .lowLatency:
            if #available(macOS 26.4, *) {
                return TranslationSession(installedSource: source, target: target, preferredStrategy: .lowLatency)
            }
            return TranslationSession(installedSource: source, target: target)
        }
    }

    /// The flavor whose models are installed, and whether any flavor could be downloaded.
    private func installedFlavor(from: String, to: String) async -> (installed: Flavor?, downloadable: Bool) {
        let source = Locale.Language(identifier: from), target = Locale.Language(identifier: to)
        guard source.languageCode == nil || source.languageCode != target.languageCode else { return (nil, false) }
        var downloadable = false
        for flavor in Flavor.allCases {
            switch await availability(flavor, source, target) {
            case .installed: return (flavor, true)
            case .supported: downloadable = true
            default: break
            }
        }
        return (nil, downloadable)
    }

    public func status(from: String, to: String) async -> TranslationPairStatus {
        let found = await installedFlavor(from: from, to: to)
        if found.installed != nil { return .installed }
        return found.downloadable ? .downloadable : .unsupported
    }

    public func translate(_ texts: [String], from: String, to: String) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        guard let flavor = await installedFlavor(from: from, to: to).installed else {
            throw CaptionTranslationError.notInstalled(from: from, to: to)
        }
        let session = session(flavor, Locale.Language(identifier: from), Locale.Language(identifier: to))
        let requests = texts.enumerated().map { index, text in
            TranslationSession.Request(sourceText: text, clientIdentifier: String(index))
        }
        let responses: [TranslationSession.Response]
        do {
            responses = try await session.translations(from: requests)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CaptionTranslationError.failed(error.localizedDescription)
        }
        var out = [String?](repeating: nil, count: texts.count)
        for response in responses {
            guard let id = response.clientIdentifier, let index = Int(id), out.indices.contains(index) else { continue }
            out[index] = response.targetText
        }
        guard out.allSatisfy({ $0 != nil }) else {
            throw CaptionTranslationError.failed("the system translated \(out.compactMap { $0 }.count) of \(texts.count) texts")
        }
        return out.map { $0! }
    }
}

/// The languages this Mac translates into.
public enum TranslationLanguages {
    /// BCP 47 languages this Mac translates `from` into right now (installed), without `from`'s own language, sorted;
    /// `[]` before macOS 26.
    public static func installedTargets(from: String) async -> [String] {
        guard #available(macOS 26, *) else { return [] }
        let source = Locale.Language(identifier: from)
        let translator = SystemCaptionTranslator()
        var targets = Set<String>()
        for target in await LanguageAvailability().supportedLanguages where target.languageCode != source.languageCode {
            if await translator.status(from: from, to: target.minimalIdentifier) == .installed {
                targets.insert(target.minimalIdentifier)
            }
        }
        return targets.sorted()
    }
}
