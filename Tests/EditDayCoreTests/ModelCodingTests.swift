import Foundation
import Testing
@testable import EditDayCore

@Suite struct ModelCodingTests {
    @Test func impossibleTimesAreNeitherOpenedNorSaved() throws {
        var project = Project.new(id: "p", title: "P")
        project.cuts = [Cut(id: "c1", source: "a", in: 0, out: 5)]
        var clip = Cutaway(id: "k", start: .t(1), end: .t(2), kind: .motion)
        clip.params = .object(["values": .object(["time": .number(5e12)])])  // a template's own number
        // Fields of a newer version, or of another tool, may hold dates.
        clip.extras = ["review": .object(["time": .number(1_766_400_000)])]
        project.cutaways = [clip]
        // Dates kept beside the video are not times in it.
        project.publish = ["youtube": .object(["time": .number(1_766_400_000)])]
        project.extras = ["review": .object(["start": .number(1_766_400_000)])]
        let good = try ProjectCoding.encode(project)
        #expect(try ProjectCoding.decode(good).cuts == project.cuts)
        let bad = String(decoding: good, as: UTF8.self).replacingOccurrences(of: "\"out\" : 5", with: "\"out\" : 1e300")
        #expect { try ProjectCoding.decode(Data(bad.utf8)) } throws: { "\($0)".contains("cuts[0].out") }
        project.cuts[0].out = 1e19
        #expect(throws: StoreError.self) { try ProjectCoding.encode(project) }
    }

    /// Projects from before suggestions could be dismissed open and save unchanged.
    @Test func dismissedSuggestionsAreOptional() throws {
        var project = Project.new(id: "p", title: "P")
        let old = try ProjectCoding.encode(project)
        #expect(!String(decoding: old, as: UTF8.self).contains("dismissedSuggestions"))
        #expect(try ProjectCoding.encode(ProjectCoding.decode(old)) == old)
        project.dismissedSuggestions = ["filler:a@1.000"]
        let read = try ProjectCoding.decode(try ProjectCoding.encode(project))
        #expect(read == project && read.extras.isEmpty)
    }

    @Test func wholeNumbersEqualThemselvesAfterASave() throws {
        let value: JSONValue = ["x": .number(2), "list": [.number(1.5), .number(-0.0)]]
        let read = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        #expect(read == value && read.hashValue == value.hashValue && Set([read, value]).count == 1)
        #expect(JSONValue.int(9_007_199_254_740_993) != .number(9_007_199_254_740_992))
        #expect(JSONValue.int(1) != .bool(true) && JSONValue.number(.infinity) != .int(.max))
    }

    @Test func fullFixtureRoundTripsByteIdentical() throws {
        let data = try TestFiles.fixture("project-full.json")
        let project = try ProjectCoding.decode(data)
        let encoded = try ProjectCoding.encode(project)
        #expect(String(decoding: encoded, as: UTF8.self) == String(decoding: data, as: UTF8.self))
        #expect(encoded == data)
    }

    @Test func fullFixtureDecodesExpectedValues() throws {
        let project = try ProjectCoding.decode(try TestFiles.fixture("project-full.json"))
        #expect(project.version == 42)
        #expect(project.layout == .unknown("split-screen"))
        #expect(project.extras["notes"] == .string("top-level unknown"))
        #expect(project.sources[0].extras["notes"] == .string("front camera"))
        #expect(project.sources[1].role == .unknown("drone"))
        #expect(project.cuts[0].speed == 1.25)
        #expect(project.cutaways[0].extras["credit"]?["license"] == .string("CC-BY-4.0"))
        #expect(project.cutaways[0].start == .word(40))
        #expect(project.cutaways[1].start == .t(12.3))
        #expect(project.cutaways[1].placement == .unknown("corner"))
        #expect(project.cutaways[0].params == nil)
        #expect(project.background == .null)
        #expect(project.script?.path == "script.md")
        #expect(project.script?.score == 0.71)
        #expect(project.script?.extras["matchedBy"] == .string("shingles"))
        #expect(project.transcript?.corrections.first?.text == "Ki")
        #expect(project.transcript?.corrections.first?.original == "Kai")
        #expect(project.transcript?.corrections.first?.start == 61.5)
        // Unknown fields in every nested type.
        #expect(project.format.extras["colorSpace"] == .string("rec709"))
        #expect(project.sources[0].display?.extras["sar"] == .string("1:1"))
        #expect(project.cuts[0].crop?.extras["smoothing"] == .number(0.8))
        #expect(project.captions.extras["tracking"] == .string("Inter"))
        #expect(project.captions.overrides[0].extras["emphasis"] == .bool(true))
        #expect(project.transcript?.extras["locale"] == .string("en-US"))
        #expect(project.transcript?.corrections[0].extras["by"] == .string("user"))
        #expect(project.extras["review"]?["bigId"] == .int(9_007_199_254_740_993))
    }

    @Test func legacyCorrectionOmitsAnchorFields() throws {
        let data = try JSONEncoder().encode(Transcript.Correction(word: 3, text: "Ki"))
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("original") && !json.contains("start"))
        let decoded = try JSONDecoder().decode(Transcript.Correction.self, from: data)
        #expect(decoded.original == nil && decoded.start == nil && decoded.word == 3)
    }

    @Test func absentAndNullAreDistinct() throws {
        var project = Project.new(id: "p", title: "P")
        let absent = try ProjectCoding.encode(project)
        #expect(!String(decoding: absent, as: UTF8.self).contains("\"background\""))
        project.background = .null
        let explicit = try ProjectCoding.encode(project)
        #expect(String(decoding: explicit, as: UTF8.self).contains("\"background\" : null"))
        #expect(try ProjectCoding.decode(explicit).background == .null)
        #expect(try ProjectCoding.decode(absent).background == nil)
    }

    @Test func newProjectDefaults() throws {
        let project = Project.new(id: "sim", title: "Sim", layout: .cutout)
        #expect(project.schemaVersion == 1)
        #expect(project.version == 0)
        #expect(project.format == Format(width: 1080, height: 1920, fps: 30))
        #expect(project.style == "default")
        #expect(project.captions.mode == "auto")
        #expect(project.sources.isEmpty && project.cuts.isEmpty && project.cutaways.isEmpty)
        #expect(try ProjectCoding.decode(try ProjectCoding.encode(project)) == project)
    }

    @Test func anchorCoding() throws {
        let anchors: [Anchor] = [.word(7), .t(1.5), .t(3)]
        let data = try JSONEncoder().encode(anchors)
        #expect(String(decoding: data, as: UTF8.self) == #"[{"word":7},{"t":1.5},{"t":3}]"#)
        #expect(try JSONDecoder().decode([Anchor].self, from: data) == anchors)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Anchor.self, from: Data(#"{"x":1}"#.utf8))
        }
    }

    @Test func jsonValueIntDoubleRoundTrip() throws {
        let input = #"[1,1.5,true,0,false,-3,1e3,"s",null,{"a":[]},12345678901,9007199254740993]"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(input.utf8))
        #expect(value.arrayValue?[6].intValue == 1000)
        var items = value.arrayValue ?? []
        items[6] = 1000  // `1e3` may decode as .int or .number depending on JSONDecoder
        #expect(JSONValue.array(items) == [1, 1.5, true, 0, false, -3, 1000, "s", .null, ["a": []], 12345678901, 9007199254740993])
        #expect(value.arrayValue?[11] == .int(9_007_199_254_740_993))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let output = String(decoding: try encoder.encode(value), as: UTF8.self)
        #expect(output == #"[1,1.5,true,0,false,-3,1000,"s",null,{"a":[]},12345678901,9007199254740993]"#)
        #expect(JSONValue.number(2).intValue == 2 && JSONValue.int(2).doubleValue == 2)
        #expect(value.arrayValue?[2] == .bool(true))
        #expect(value.arrayValue?[0].intValue == 1)
        #expect(value.arrayValue?[1].intValue == nil)
    }

    @Test func openEnumsRoundTripUnknownValues() throws {
        for raw in ["ab-roll", "cutout", "split"] {
            let kind = LayoutKind(rawValue: raw)
            #expect(kind.rawValue == raw)
            let data = try JSONEncoder().encode(kind)
            #expect(try JSONDecoder().decode(LayoutKind.self, from: data) == kind)
        }
        #expect(LayoutKind(rawValue: "ab-roll") == .abRoll)
        #expect(SourceRole(rawValue: "broll") == .broll)
        #expect(CutawayKind(rawValue: "motion") == .motion)
        #expect(CutawayPlacement(rawValue: "x") == .unknown("x"))
    }

    @Test func rejectsUnsupportedSchemaVersion() {
        let data = Data(#"{"schemaVersion":2,"id":"x","title":"x","version":0,"layout":"ab-roll","format":{"width":1,"height":1,"fps":30}}"#.utf8)
        #expect(throws: StoreError.unsupportedSchemaVersion(2)) { try ProjectCoding.decode(data) }
        let none = Data(#"{"id":"x"}"#.utf8)
        #expect {
            try ProjectCoding.decode(none)
        } throws: { error in
            if case .decode = error as? StoreError { return true }
            return false
        }
    }

    @Test func migrateIsNoOpForV1() throws {
        let json: JSONValue = ["schemaVersion": 1, "id": "x"]
        #expect(try ProjectCoding.migrate(json, from: 1) == json)
    }
}
