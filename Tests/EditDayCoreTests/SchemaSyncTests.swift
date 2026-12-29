import Foundation
import Testing
@testable import EditDayCore

@Suite struct SchemaSyncTests {
    private func schema() throws -> JSONValue {
        let url = TestFiles.repoRoot.appendingPathComponent("Schemas/project.schema.json")
        return try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))
    }

    private func check(_ node: JSONValue?, known: [String], name: String) {
        let properties = Set(node?["properties"]?.objectValue?.keys.map { $0 } ?? [])
        let required = Set(node?["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        #expect(properties == Set(known), "\(name): schema properties differ from model keys")
        #expect(required.isSubset(of: properties), "\(name): required ⊄ properties")
        #expect(node?["additionalProperties"] == .bool(true), "\(name): additionalProperties must be true")
    }

    @Test func topLevelMatchesProject() throws {
        let root = try schema()
        #expect(root["$schema"] == .string("https://json-schema.org/draft/2020-12/schema"))
        check(root, known: Project.knownKeys, name: "project")
        check(root["properties"]?["cover"], known: VideoCover.CodingKeys.allCases.map(\.rawValue), name: "cover")
    }

    @Test func defsMatchModels() throws {
        let defs = try schema()["$defs"]
        check(defs?["source"], known: Source.CodingKeys.allCases.map(\.rawValue), name: "source")
        check(defs?["blenderRecipe"], known: BlenderRecipe.CodingKeys.allCases.map(\.rawValue), name: "blenderRecipe")
        check(defs?["cut"], known: Cut.CodingKeys.allCases.map(\.rawValue), name: "cut")
        check(defs?["transition"], known: ClipTransition.CodingKeys.allCases.map(\.rawValue), name: "transition")
        check(defs?["transform"], known: OverlayTransform.CodingKeys.allCases.map(\.rawValue), name: "transform")
        check(defs?["clipFades"], known: ClipFades.CodingKeys.allCases.map(\.rawValue), name: "clipFades")
        check(defs?["punchIn"], known: PunchIn.CodingKeys.allCases.map(\.rawValue), name: "punchIn")
        check(defs?["audioDuck"], known: AudioDuck.CodingKeys.allCases.map(\.rawValue), name: "audioDuck")
        check(defs?["volumeKeyframe"], known: VolumeKeyframe.CodingKeys.allCases.map(\.rawValue), name: "volumeKeyframe")
        check(defs?["overlayAnimation"], known: OverlayAnimation.CodingKeys.allCases.map(\.rawValue), name: "overlayAnimation")
        check(defs?["stabilization"], known: Stabilization.CodingKeys.allCases.map(\.rawValue), name: "stabilization")
        check(defs?["cutaway"], known: Cutaway.CodingKeys.allCases.map(\.rawValue), name: "cutaway")
        check(defs?["splitSettings"], known: SplitSettings.CodingKeys.allCases.map(\.rawValue), name: "splitSettings")
        check(defs?["format"], known: Format.CodingKeys.allCases.map(\.rawValue), name: "format")
        check(defs?["pixelSize"], known: PixelSize.CodingKeys.allCases.map(\.rawValue), name: "pixelSize")
        check(defs?["crop"], known: Crop.CodingKeys.allCases.map(\.rawValue), name: "crop")
        check(defs?["captions"], known: Captions.CodingKeys.allCases.map(\.rawValue), name: "captions")
        check(defs?["captionKeyword"], known: Captions.Keyword.CodingKeys.allCases.map(\.rawValue), name: "captionKeyword")
        check(defs?["captionTranslation"], known: Captions.Translation.CodingKeys.allCases.map(\.rawValue), name: "captionTranslation")
        check(defs?["translatedCard"], known: Captions.Translation.Card.CodingKeys.allCases.map(\.rawValue), name: "translatedCard")
        check(
            defs?["captionOverride"], known: Captions.Override.CodingKeys.allCases.map(\.rawValue),
            name: "captionOverride")
        check(defs?["transcript"], known: Transcript.CodingKeys.allCases.map(\.rawValue), name: "transcript")
        check(
            defs?["correction"], known: Transcript.Correction.CodingKeys.allCases.map(\.rawValue),
            name: "correction")
        check(defs?["scriptLink"], known: ScriptLink.CodingKeys.allCases.map(\.rawValue), name: "scriptLink")
        check(defs?["background"], known: ProjectBackground.CodingKeys.allCases.map(\.rawValue), name: "background")
        check(
            defs?["backgroundMotion"], known: ProjectBackground.Motion.CodingKeys.allCases.map(\.rawValue),
            name: "backgroundMotion")
        check(defs?["colorAdjust"], known: ColorAdjust.CodingKeys.allCases.map(\.rawValue), name: "colorAdjust")
        #expect(Set(defs?["colorAdjust"]?["properties"]?["lut"]?["properties"]?.objectValue?.keys.map { $0 } ?? []) == Set(AppliedLUT.CodingKeys.allCases.map(\.rawValue)))
        #expect(defs?["anchor"]?["oneOf"]?.arrayValue?.count == 2)
    }
}
