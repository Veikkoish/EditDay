import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct GraphicStarterTests {
    @Test func everyTemplateCanBeAddedWithItsSample() async throws {
        let names = Set(MotionPipeline().templates().map(\.name))
        #expect(Set(GraphicStarter.all.map(\.template)) == names.subtracting(["text-card"]))
        let fixture = try SessionFixture()
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        for starter in GraphicStarter.all {
            let schema = MotionPipeline().templates().first { $0.name == starter.template }?.schema
            #expect(MotionSettings.unusable(starter.values, schema: try #require(schema)) == [])
            let added = try await session.addGraphic(starter, at: 0, expected: EditBase(await session.snapshot))
            #expect(added.snapshot.project.cutaways.last?.params?["template"]?.stringValue == starter.template)
            try await session.undo()
        }
        withExtendedLifetime(fixture) {}
    }

    @Test func aSecondGraphicGoesOnTheOtherTrackAndAThirdIsRefused() async throws {
        let fixture = try SessionFixture()
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        let starter = GraphicStarter.all[0], total = await session.content.duration
        var lanes: [Int] = []
        let taken = Set(await session.content.timeline.cutaways.map(\.lane))
        for _ in 0..<(2 - taken.intersection([0, 1]).count) {
            let made = try await session.addGraphic(starter, at: total / 2, expected: EditBase(await session.snapshot))
            lanes.append(try #require(made.snapshot.project.cutaways.last?.lane))
        }
        #expect(Set(lanes).count == lanes.count)
        let base = EditBase(await session.snapshot)
        await #expect(throws: PipelineError.self) { _ = try await session.addGraphic(starter, at: total / 2, expected: base) }
        withExtendedLifetime(fixture) {}
    }

    @Test func colorsGoToEveryGraphicThatHasThem() async throws {
        let fixture = try SessionFixture()
        func graphic(_ id: String, _ template: String, lane: Int = 0, _ values: JSONValue) -> Cutaway {
            var c = Cutaway(id: id, start: .t(0), end: .t(1), kind: .motion,
                            params: ["template": .string(template), "backdrop": "none", "values": values])
            c.lane = lane
            return c
        }
        try fixture.store.mutate(command: "test") { p in
            p.cutaways = [graphic("m1", "counter", ["to": 5, "lineColor": "#112233"]), graphic("m2", "timeline", ["events": [["when": "1", "what": "a"]]]),
                          graphic("m3", "text-card", ["text": "x", "color": "#FF0000"]), graphic("m4", "counter", lane: 1, ["to": 6])]
            return "graphics"
        }
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        let start = await session.snapshot
        let done = try await session.useLook(of: "m1", locked: [1], expected: EditBase(start))
        #expect(done.changed == ["m2", "m3"])
        #expect(done.snapshot.version == start.version + 1)
        let values = { (id: String) in done.snapshot.project.cutaways.first { $0.id == id }?.params?["values"] }
        #expect(values("m2")?["lineColor"] == "#112233" && values("m2")?["accentColor"] == nil)
        // A text card has no lines, and gets the text color the first graphic shows by default.
        #expect(values("m3")?["lineColor"] == nil && values("m3")?["color"] == "#FFFFFF")
        #expect(values("m4")?["lineColor"] == nil)
        let base = EditBase(done.snapshot)
        await #expect(throws: PipelineError.self) { _ = try await session.useLook(of: "m1", locked: [1], expected: base) }
        withExtendedLifetime(fixture) {}
    }
}
