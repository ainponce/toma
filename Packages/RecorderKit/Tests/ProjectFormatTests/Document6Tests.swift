// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import RecorderKitTestSupport
import Testing
// @testable for `ProjectJSON.compactEncoder()`, the encoder a `JSONValue` goes through.
@testable import ProjectFormat

private func ns(_ nanoseconds: UInt64) -> HostTime { HostTime(nanoseconds: nanoseconds) }

private func parsed(_ text: String) throws -> JSONValue {
    try ProjectJSON.decoder().decode(JSONValue.self, from: Data(text.utf8))
}

private func compact(_ value: some Encodable) throws -> String {
    String(decoding: try ProjectJSON.compactEncoder().encode(value), as: UTF8.self)
}

private func pretty(_ value: some Encodable) throws -> String {
    String(decoding: try ProjectJSON.encoder().encode(value), as: UTF8.self)
}

extension JSONValue {
    /// The member `key` of an object; `nil` removes it. Reading or writing it on anything else does nothing.
    fileprivate subscript(key: String) -> JSONValue? {
        get {
            guard case let .object(members) = self else { return nil }
            return members[key]
        }
        set {
            guard case var .object(members) = self else { return }
            members[key] = newValue
            self = .object(members)
        }
    }
}

/// `DocumentV4Example`, whose transcription is two words of `take-001` ("Hola," and "mundo."), with what version 6 adds
/// away from its legacy value (subtítulos traducidos design): its captions in English, the first word's from the script
/// and the second's translated on the Mac.
enum DocumentV6Example {
    static let translation = CaptionTranslation(
        from: "es-AR", language: "en",
        segments: [
            TranslatedSegment(take: "take-001", start: ns(81_235_000_000_000), end: ns(81_235_400_000_000), text: "Hello,", by: .script),
            TranslatedSegment(take: "take-001", start: ns(81_235_500_000_000), end: ns(81_236_000_000_000), text: "world.", by: .device),
        ])

    static let document: EditDocument = {
        var document = DocumentV4Example.document
        document.captions.translation = translation
        return document
    }()
}

/// `DocumentV4Example` as phases 4 and 5 wrote it, in version 5: the canonical of version 4 migrated once.
private func version5() throws -> JSONValue {
    try DocumentMigration.migrate(parsed(DocumentV4Example.canonical), from: 4)
}

// MARK: - The migration from 5

@Test func version5MigratesToVersion6() throws {
    // A document of phases 4 and 5, read in version 6: nothing added, `captions.translation` left out.
    let v5 = try version5()
    #expect(v5["documentVersion"] == .integer(5))
    #expect(EditDocument.currentVersion == 6)
    let text = try pretty(v5)
    let document = try EditDocument.decode(Data(text.utf8))
    #expect(document.documentVersion == 6)
    #expect(document.captions.translation == nil)
    #expect(document == DocumentV4Example.document)
    #expect(try EditDocument.decode(json: v5) == document)
    #expect(EditDocument.writtenVersion(of: Data(text.utf8)) == 5)
    // Its JSON in version 6 is the one of version 5 but for `documentVersion`, and reverted it is the bytes phases 4 and
    // 5 wrote.
    var same = try JSONValue(encoding: document)
    #expect(same["documentVersion"] == .integer(6))
    same["documentVersion"] = .integer(5)
    #expect(same == v5)
    let back = try #require(DocumentMigration.reverted(JSONValue(encoding: document), to: 5))
    #expect(back == v5)
    #expect(try pretty(back) == text)
    // Inside the `create` of a log of phases 4 and 5.
    let line = #"{"app":{"name":"Toma","version":"0.6.0"},"document":"# + (try compact(v5)) + #","seq":1,"type":"create"}"#
    #expect(try EditLogEntry(jsonLine: line) == .create(seq: 1, document: document, app: AppInfo(name: "Toma", version: "0.6.0")))

    // The row of the table: additive, and it adds no place.
    #expect(DocumentMigration.isAdditive(from: 5))
    #expect(!DocumentMigration.isAdditive(from: 6))
    #expect(DocumentMigration.addedPlaces[5] == [])
    #expect(DocumentMigration.addedPlaces.keys.sorted() == [1, 2, 3, 4, 5])
    #expect(try DocumentMigration.migrate(v5, from: 5) == (try JSONValue(encoding: document)))
    // From 1, every step up to 6, and back down to each.
    let v1 = try parsed(DocumentV1Example.canonical)
    var steps = [v1]
    for from in 1...5 { steps.append(try DocumentMigration.migrate(steps[from - 1], from: from)) }
    #expect(steps[5] == (try JSONValue(encoding: DesignExample.document)))
    #expect(try EditDocument.decode(json: v1) == DesignExample.document)
    #expect(DesignExample.document.documentVersion == 6)
    for version in 1...6 {
        #expect(DocumentMigration.reverted(steps[5], to: version) == steps[version - 1], "\(version)")
    }
    #expect(try EditDocument.decode(Data(DocumentV4Example.canonical.utf8)) == DocumentV4Example.document)
}

@Test func aDocumentWithoutTranslationStaysInItsVersion() throws {
    // What a document holds decides its oldest version: without a translation, never 6.
    #expect(DocumentMigration.oldestVersion(holding: DesignExample.document) == 1)
    #expect(DocumentMigration.oldestVersion(holding: DocumentV3Example.document) == 3)
    #expect(DocumentMigration.oldestVersion(holding: DocumentV4Example.document) == 4)
    var titled = DocumentV4Example.document
    titled.info = ProjectInfo(title: "Demo de Toma", summary: "")
    #expect(DocumentMigration.oldestVersion(holding: titled) == 5)
    #expect(DocumentMigration.oldestVersion(holding: titled, from: 2) == 5)
    #expect(DocumentMigration.oldestVersion(holding: DocumentV6Example.document) == 6)
    #expect(DocumentMigration.oldestVersion(holding: DocumentV6Example.document, from: 2) == 6)
    // An empty translation is still a translation: version 6.
    var empty = DocumentV4Example.document
    empty.captions.translation = CaptionTranslation(from: "es-AR", language: "en", segments: [])
    #expect(DocumentMigration.oldestVersion(holding: empty) == 6)
    // Taking the translation away gives the document of before, in its version, with the same bytes.
    var removed = DocumentV6Example.document
    removed.captions.translation = nil
    #expect(removed == DocumentV4Example.document)
    #expect(try pretty(removed) == (try pretty(DocumentV4Example.document)))
    #expect(DocumentMigration.oldestVersion(holding: removed) == 4)
    // A document of version 5 written in version 5 again, and the legacy document of a take, are what they were.
    let v5 = try version5()
    let written = try #require(DocumentMigration.reverted(JSONValue(encoding: EditDocument.decode(json: v5)), to: 5))
    #expect(written == v5)
    let legacy = EditDocument.legacy(
        take: TakeRecord(id: "take-001", status: .complete, startedAt: Date(timeIntervalSince1970: 0), tracks: []), events: [])
    #expect(legacy.captions.translation == nil)
    #expect(try JSONValue(encoding: legacy)["captions"]?["translation"] == nil)
    #expect(DocumentMigration.oldestVersion(holding: legacy, from: 2) == 2)
}

@Test func migratedVersion5HasNoTranslation() throws {
    let v5 = try version5()
    let migrated = try DocumentMigration.migrate(v5, from: 5)
    #expect(migrated["documentVersion"] == .integer(6))
    #expect(migrated["captions"]?["translation"] == nil)
    // Nothing else.
    var rest = migrated
    rest["documentVersion"] = .integer(5)
    #expect(rest == v5)

    // A `translation` in a document of version 5 is what version 5 has no place for: damaged, never read as version 6.
    var withTranslation = v5
    withTranslation["captions"]?["translation"] = try JSONValue(encoding: DocumentV6Example.translation)
    #expect(throws: EditChangeError.invalidDocument("/captions/translation")) { try DocumentMigration.migrate(withTranslation, from: 5) }
    #expect(throws: DecodingError.self) { try EditDocument.decode(json: withTranslation) }
    #expect(throws: DecodingError.self) { try EditDocument.decode(Data(compact(withTranslation).utf8)) }
    for (document, version) in [(v5, 4), (v5, 6), (migrated, 5), (migrated, 6)] {
        #expect(throws: EditChangeError.invalidDocument("/documentVersion"), "\(version)") {
            try DocumentMigration.migrate(document, from: version)
        }
    }

    // A document that uses what version 6 adds has no version 5, nor any older; one with every member of version 6 at
    // its legacy value has all of them.
    let example = try JSONValue(encoding: DocumentV6Example.document)
    var onlyEmpty = migrated
    onlyEmpty["captions"]?["translation"] = .object(["from": .string("es-AR"), "language": .string("en"), "segments": .array([])])
    for (name, document) in [("example", example), ("empty", onlyEmpty)] {
        for version in 1...5 {
            #expect(DocumentMigration.reverted(document, to: version) == nil, "\(name) \(version)")
        }
        #expect(DocumentMigration.reverted(document, to: 6) == document, "\(name)")
    }
    #expect(DocumentMigration.reverted(migrated, to: 5) == v5)
    #expect(DocumentMigration.reverted(migrated, to: 4) == (try parsed(DocumentV4Example.canonical)))

    // Everything commutes with it, carried as it is: it adds no place. Only the whole document and `documentVersion` do
    // not.
    let captions = try #require(v5["captions"])
    var shown = captions
    shown["show"] = .bool(false)
    let changes: [EditChange] = [
        .set(path: try JSONPointer("/captions"), before: captions, after: shown),
        .set(path: try JSONPointer("/captions/show"), before: .bool(true), after: .bool(false)),
        .set(path: try JSONPointer("/style/padding"), before: .number(0.08), after: .number(0.1)),
        .set(path: try JSONPointer("/info"), before: .null, after: .object(["summary": .string(""), "title": .string("Demo")])),
    ]
    for change in changes {
        #expect(DocumentMigration.carried(change, from: 5) == change, "\(change.place)")
        #expect(!DocumentMigration.touchesAddedFields(change, from: 5), "\(change.place)")
    }
    let version = EditChange.set(path: try JSONPointer("/documentVersion"), before: .integer(5), after: .integer(6))
    #expect(DocumentMigration.touchesAddedFields(version, from: 5))
    #expect(DocumentMigration.follows(from: 5, to: 6, atVersion: 5))
    #expect(!DocumentMigration.follows(from: 6, to: 7, atVersion: 6))
}

// MARK: - The document of version 6

@Test func version6ExampleRoundTrips() throws {
    let document = DocumentV6Example.document
    #expect(document.documentVersion == 6)
    let text = try pretty(document)
    #expect(try EditDocument.decode(Data(text.utf8)) == document)
    #expect(try EditDocument.decode(ProjectJSON.compactEncoder().encode(document)) == document)
    #expect(document.heldJSON() == (try JSONValue(encoding: document)))
    let create = EditLogEntry.create(seq: 1, document: document, app: AppInfo(name: "Toma", version: "0.7.0"))
    #expect(try EditLogEntry(jsonLine: create.jsonLine()) == create)
    // `translation` last of the captions, with its keys and each segment's in alphabetical order.
    #expect(
        try compact(DocumentV6Example.translation)
            == #"{"from":"es-AR","language":"en","segments":["#
            + #"{"by":"script","end":81235400000000,"start":81235000000000,"take":"take-001","text":"Hello,"},"#
            + #"{"by":"device","end":81236000000000,"start":81235500000000,"take":"take-001","text":"world."}]}"#)
    let captions = try compact(document.captions)
    #expect(captions.hasPrefix(#"{"show":true,"style":{"#))
    #expect(captions.hasSuffix(#""uppercase":true},"translation":"# + (try compact(DocumentV6Example.translation)) + "}"))
    // Without one, the captions are written as before: no `translation`, never `null`.
    let before = try compact(DocumentV4Example.document.captions)
    #expect(!before.contains("translation") && !before.contains("null"))
    #expect(
        try compact(CaptionPlan.legacy)
            == #"{"show":false,"style":{"highlight":true,"highlightColor":[1,0.8392156862745098,0.0392156862745098,1],"#
            + #""position":"bottom","preset":"bold","size":"medium","uppercase":false}}"#)
    #expect(CaptionPlan(show: false, style: .default) == .legacy)
    #expect(CaptionPlan.legacy.translation == nil)
    #expect(!(try pretty(DesignExample.document)).contains("\"translation\""))
    #expect(try ProjectJSON.decoder().decode(CaptionPlan.self, from: Data(before.utf8)) == DocumentV4Example.document.captions)

    // The translation, through the JSON the editor applies changes to: added from `null` and taken away again.
    let json = try #require(DocumentV4Example.document.heldJSON())
    let add = try #require(DocumentV4Example.document.setChange("/captions/translation", DocumentV6Example.translation))
    #expect(
        add == .set(
            path: try JSONPointer("/captions/translation"), before: .null, after: try JSONValue(encoding: DocumentV6Example.translation)))
    let fast = try DocumentV4Example.document.applying([add], json: json)
    #expect(fast.document == document)
    #expect(fast.document == (try DocumentV4Example.document.applying([add])))
    #expect(fast.json == (try JSONValue(encoding: document)))
    let removed = try fast.document.applying([add.inverse], json: fast.json)
    #expect(removed.document == DocumentV4Example.document)
    #expect(removed.json == json)
    #expect(document.setChange("/captions/translation", CaptionTranslation?.none) == add.inverse)
    // A segment changed by its pointer.
    let segment = try JSONPointer("/captions/translation/segments/1/text")
    let edited = try document.applying([.set(path: segment, before: .string("world."), after: .string("everyone."))], json: fast.json)
    #expect(edited.document.captions.translation?.segments[1].text == "everyone.")
    #expect(edited.json == (try JSONValue(encoding: edited.document)))
}

@Test func translationValuesAndFieldsAreClosed() throws {
    #expect(TranslationSource.allCases == [.script, .device])
    #expect(TranslationSource.script.rawValue == "script" && TranslationSource.device.rawValue == "device")
    let segment = try JSONValue(encoding: DocumentV6Example.translation.segments[0])
    #expect(try segment.decoded(as: TranslatedSegment.self) == DocumentV6Example.translation.segments[0])
    // A `by` this version does not know, or a field missing: the document is damaged, not newer.
    var unknown = segment
    unknown["by"] = .string("human")
    #expect(throws: DecodingError.self) { try unknown.decoded(as: TranslatedSegment.self) }
    for key in ["by", "end", "start", "take", "text"] {
        var missing = segment
        missing[key] = nil
        #expect(throws: DecodingError.self, "\(key)") { try missing.decoded(as: TranslatedSegment.self) }
    }
    let translation = try JSONValue(encoding: DocumentV6Example.translation)
    for key in ["from", "language", "segments"] {
        var missing = translation
        missing[key] = nil
        #expect(throws: DecodingError.self, "\(key)") { try missing.decoded(as: CaptionTranslation.self) }
    }
    var document = try JSONValue(encoding: DocumentV6Example.document)
    document["captions"]?["translation"]?["segments"] = .array([unknown])
    #expect(throws: DecodingError.self) { try EditDocument.decode(json: document) }
    // A key it does not know is ignored, as everywhere.
    var later = segment
    later["confidence"] = .number(0.9)
    #expect(try later.decoded(as: TranslatedSegment.self) == DocumentV6Example.translation.segments[0])
}

@Test func aVersionNewerThan6IsRefused() throws {
    #expect(throws: EditDocumentError.newerVersion(7)) {
        try EditDocument.decode(Data(#"{"documentVersion":7,"aspect":"4:3"}"#.utf8))
    }
    var newer = try JSONValue(encoding: DocumentV6Example.document)
    newer["documentVersion"] = .integer(7)
    #expect(throws: EditDocumentError.newerVersion(7)) { try EditDocument.decode(json: newer) }
    let line = #"{"app":{"name":"Toma","version":"0.8.0"},"document":"# + (try compact(newer)) + #","seq":1,"type":"create"}"#
    #expect(throws: EditDocumentError.newerVersion(7)) { try EditLogEntry(jsonLine: line) }
    try withTemporaryDirectory { dir in
        let url = dir.appending(path: "edit-log.jsonl")
        let create = EditLogEntry.create(seq: 1, document: DocumentV6Example.document, app: AppInfo(name: "Toma", version: "0.7.0"))
        try Data((try create.jsonLine() + "\n" + EditLogEntry.migrate(seq: 2, from: 6, to: 7).jsonLine() + "\n").utf8).write(to: url)
        #expect(throws: EditDocumentError.newerVersion(7)) { try EditLogReader.read(url) }
        // A `migrate` to 6 is one this app follows.
        let v5 = EditLogEntry.create(seq: 1, document: DocumentV4Example.document, app: AppInfo(name: "Toma", version: "0.6.0"))
        try Data((try v5.jsonLine(writingDocumentAt: 5) + "\n" + EditLogEntry.migrate(seq: 2, from: 5, to: 6).jsonLine() + "\n").utf8)
            .write(to: url)
        #expect(try EditLogReader.read(url).createVersion == 5)
        // A document with a translation is never written in version 5.
        #expect(throws: (any Error).self) {
            try EditLogEntry.create(seq: 1, document: DocumentV6Example.document, app: AppInfo(name: "Toma", version: "0.7.0"))
                .jsonLine(writingDocumentAt: 5)
        }
    }
}

@Test func translationLimits() {
    #expect(CaptionTranslation.segmentLimit == 20_000)
    #expect(TranslatedSegment.textLimit == 2000)
}

/// A change of the captions that leaves their translation alone (showing them, their style) decodes them without it
/// through the JSON the editor applies changes to, and keeps the translation as it is: the same document and JSON, or the
/// same error, as `applying(_:)`. One that touches the translation, or the captions whole, decodes them whole.
@Test func aChangeOfTheCaptionsKeepsTheirTranslation() throws {
    let document = DocumentV6Example.document
    let json = try #require(document.heldJSON())
    func set(_ path: String, _ before: JSONValue, _ after: JSONValue) throws -> EditChange {
        .set(path: try JSONPointer(path), before: before, after: after)
    }
    var style = document.captions.style
    style.preset = document.captions.style.preset == .minimal ? .classic : .minimal
    let captions = try JSONValue(encoding: document.captions)
    let lists: [[EditChange]] = [
        [try #require(document.setChange("/captions/show", !document.captions.show))],
        [try #require(document.setChange("/captions/style/preset", document.captions.style.preset == .bold ? CaptionPreset.classic : .bold))],
        [try #require(document.setChange("/captions/style", style))],
        [try #require(document.setChange("/captions/show", !document.captions.show)), try #require(document.setChange("/aspect", Aspect.square))],
        // The translation itself, and the captions whole.
        [try #require(document.setChange("/captions/translation/segments/1/text", "everyone."))],
        [try #require(document.setChange("/captions/show", !document.captions.show)),
         try #require(document.setChange("/captions/translation", CaptionTranslation?.none))],
        [try set("/captions", captions, try JSONValue(encoding: CaptionPlan(show: true, style: style)))],
        // Refused, with the error of `applying(_:)`.
        [try set("/captions/style/preset", .string("bold"), .string("loud"))],
        [try set("/captions/extra", .null, .integer(1))],
        [try set("/captions/translation/segments/0/by", .string("script"), .string("human"))],
    ]
    for (k, changes) in lists.enumerated() {
        let expected = Result { () throws(EditChangeError) in try document.applying(changes) }
        let fast = Result { () throws(EditChangeError) in try document.applying(changes, json: json) }
        switch (expected, fast) {
        case let (.success(a), .success(b)):
            #expect(b.document == a, "\(k)")
            #expect(b.json == (try JSONValue(encoding: a)), "\(k)")
        case let (.failure(a), .failure(b)):
            #expect(a == b, "\(k)")
        default:
            Issue.record("\(k): \(expected) and \(fast)")
        }
    }
    // Shown and hidden again, from the JSON each gave: the translation never moves.
    let show = try #require(document.setChange("/captions/show", !document.captions.show))
    let shown = try document.applying([show], json: json)
    #expect(shown.document.captions.translation == DocumentV6Example.translation)
    let hidden = try shown.document.applying([show.inverse], json: shown.json)
    #expect(hidden.document == document && hidden.json == json)
}
