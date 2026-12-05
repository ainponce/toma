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

@Test func aDetectedLanguageKeepsItsScript() {
    #expect(ScriptLanguage.regional(detected: "zh-Hans", preferred: ["zh-Hant-TW"]) == "zh-Hans")
    #expect(ScriptLanguage.regional(detected: "zh-Hant", preferred: ["zh-Hant-TW"]) == "zh-Hant-TW")
    #expect(ScriptLanguage.regional(detected: "zh", preferred: ["zh-Hant-TW"]) == "zh")
    #expect(ScriptLanguage.regional(detected: "zh", preferred: ["zh-Hans-CN"]) == "zh-Hans-CN")
    #expect(ScriptLanguage.regional(detected: "es", preferred: ["es-419"]) == "es-419")
}
