import Foundation
import Testing
@testable import EditDayCore

@Suite struct OverlayTransformTests {
    @Test func legacyProjectAndUnknownFieldsRoundTrip() throws {
        let data = try TestFiles.fixture("project-full.json")
        let project = try ProjectCoding.decode(data)
        #expect(project.cutaways.allSatisfy { $0.transform == nil })
        #expect(try ProjectCoding.encode(project) == data)
        var edited = project
        edited.cutaways[0].transform = OverlayTransform(x: 0.2, y: -0.3, scale: 0.8, opacity: 0.4)
        let decoded = try ProjectCoding.decode(ProjectCoding.encode(edited))
        #expect(decoded == edited)
        #expect(decoded.cutaways[0].extras == project.cutaways[0].extras)
    }

    @Test func validatesAndMapsOnlyValidTransforms() {
        let valid = OverlayTransform(x: -2, y: 2, scale: 0.1, opacity: 0)
        #expect(valid.isValid && !valid.isIdentity)
        #expect(OverlayTransform().isIdentity)
        #expect(!OverlayTransform(x: .infinity).isValid)
        #expect(!OverlayTransform(scale: 0).isValid)
        #expect(!OverlayTransform(opacity: 1.1).isValid)
        var c = Cutaway(id: "g", start: .t(0), end: .t(2), kind: .photo, asset: "a.png")
        let map = TimelineMap(cuts: [Cut(id: "c", source: "a", in: 0, out: 4)])
        c.transform = valid
        let mapped = TimelineBuilder.mapCutaways([c], words: nil, map: map, talentSourceId: "a", format: .vertical1080)
        #expect(mapped.kept.first?.transform == valid)
        c.transform = OverlayTransform(scale: .nan)
        let invalid = TimelineBuilder.mapCutaways([c], words: nil, map: map, talentSourceId: "a", format: .vertical1080)
        #expect(invalid.kept.count == 1 && invalid.kept.first?.transform == nil)
    }
}
