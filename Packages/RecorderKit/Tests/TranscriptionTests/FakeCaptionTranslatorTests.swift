// SPDX-License-Identifier: GPL-3.0-or-later
import RecorderKitTestSupport
import Testing
import Transcription

@Test func theFakeTranslatorTranslatesInOrderAndRecordsItsCalls() async throws {
    let fake = FakeCaptionTranslator()
    #expect(await fake.status(from: "es", to: "en") == .installed)
    let out = try await fake.translate(["hola", "adiós"], from: "es", to: "en")
    #expect(out == ["[en] hola", "[en] adiós"])
    #expect(fake.calls.count == 1)
    #expect(fake.calls[0].texts == ["hola", "adiós"] && fake.calls[0].from == "es" && fake.calls[0].to == "en")
}

@Test func theFakeTranslatorReportsTheStatusItWasGiven() async {
    let fake = FakeCaptionTranslator(status: .downloadable, translate: { $0.uppercased() })
    #expect(await fake.status(from: "es", to: "en") == .downloadable)
}

@Test func beforeMacOS26NoLanguageIsAnInstalledTarget() async {
    if #unavailable(macOS 26) { #expect(await TranslationLanguages.installedTargets(from: "es").isEmpty) }
}
