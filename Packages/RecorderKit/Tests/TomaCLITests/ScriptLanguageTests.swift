// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
@testable import toma

@Test func aDetectedLanguageTakesTheRegionOfTheMacsFirstOne() {
    #expect(ScriptLanguage.regional(detected: "es", preferred: ["es-AR", "en-US"]) == "es-AR")
    #expect(ScriptLanguage.regional(detected: "en", preferred: ["es-AR"]) == "en")
    #expect(ScriptLanguage.regional(detected: "es", preferred: []) == "es")
    #expect(ScriptLanguage.regional(detected: "es", preferred: ["en-US", "es-AR"]) == "es")
    #expect(ScriptLanguage.regional(detected: "zh-Hans", preferred: ["zh-Hans-CN"]) == "zh-Hans-CN")
}
