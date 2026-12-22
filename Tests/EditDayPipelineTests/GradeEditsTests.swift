import EditDayCore
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

struct GradeEditsTests {
    /// The fixture has no cuts: grading its one implied clip writes it down.
    @Test func setsNudgesAndResetsAsOneVersionEach() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        let start = try f.store.load().version
        let first = try await edits.setGrade(["V1:c1", "video"], fields: ["exposure=0.5", "lift.hue=200", "lift.amount=0.1"])
        #expect(first.version == start + 1)
        var project = try f.store.load()
        #expect(project.cuts.count == 1 && project.cuts[0].adjust?.exposure == 0.5 && project.grade?.lift.hue == 200)
        _ = try await edits.setGrade(["V1:c1"], fields: ["exposure-=0.2"])
        #expect(abs((try f.store.load().cuts[0].adjust?.exposure ?? 0) - 0.3) < 1e-9)
        let same = try await edits.setGrade(["V1:c1"], fields: ["exposure+=0"])
        #expect(same.version == start + 2 && same.lines[0].contains("nothing changed"))
        _ = try await edits.resetGrade(["clips", "video"])
        project = try f.store.load()
        #expect(project.cuts[0].adjust == nil && project.grade == nil)
    }

    @Test func overlaysHaveTheirOwnGradeAndMotionGraphicsNone() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        let id = try #require(try await edits.addCutaway(file: AgentEditsTests.picture(in: f.dir), at: 1, lane: 0, mediaIn: 0, duration: 1, name: nil).id)
        _ = try await edits.setGrade([id], fields: ["saturation=-1"])
        let project = try f.store.load()
        #expect(project.cutaways[0].adjust?.saturation == -1 && project.cuts.isEmpty)
        let content = try await edits.open().content
        #expect(content.timeline.cutaways[0].adjust?.saturation == -1)
        #expect(content.gradeClip(at: 1.5)?.id == id && content.gradeClip(at: 0.5)?.id == "V1:c1")
        await #expect(throws: PipelineError.self) { _ = try await edits.setGrade(["nope"], fields: ["tint=0.1"]) }
        await #expect(throws: PipelineError.self) { _ = try await edits.setGrade([id], fields: ["glow=0.1"]) }
        #expect(try f.store.load().version == project.version)
    }

    @Test func looksGoOnTheVideoAndCanBeSavedForOtherProjects() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        let library = LookLibrary(paths: EditDayPaths(home: f.dir.appendingPathComponent("home"), userHome: f.dir))
        _ = try await edits.applyLook("cinematic", ["video"], amount: 0.6, library: library)
        #expect(try f.store.load().grade?.look?.name == "Cinematic" && f.store.load().grade?.look?.amount == 0.6)
        _ = try await edits.applyLook("none", ["video"], amount: nil, library: library)
        #expect(try f.store.load().grade == nil)
        await #expect(throws: PipelineError.self) { _ = try await edits.applyLook("sparkle", ["video"], amount: nil, library: library) }

        _ = try await edits.setGrade(["video"], fields: ["temperature=0.2", "contrast=0.1"])
        _ = try await edits.saveLook("Friday Warm", from: "video", note: "", library: library)
        #expect(library.all.first?.name == "Friday Warm" && library.all.count == ColorLook.builtIn.count + 1)
        _ = try await edits.applyLook("friday warm", ["V1:c1"], amount: nil, library: library)
        // The values are in the project, so losing the library changes nothing.
        try library.remove(try library.look(named: "friday-warm"))
        #expect(try f.store.load().cuts[0].adjust?.look?.grade.temperature == 0.2)
        #expect(throws: PipelineError.self) { try library.remove(ColorLook.builtIn[0]) }
    }

    /// "Cinematic, a bit warmer, save that": the saved look must give the picture the user approved.
    @Test func aChangedLookIsSavedAsItLooked() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        let library = LookLibrary(paths: EditDayPaths(home: f.dir.appendingPathComponent("home"), userHome: f.dir))
        func video() throws -> ColorAdjust { try #require(try f.store.load().grade) }
        func same(_ a: ColorAdjust, _ b: ColorAdjust) -> Bool {
            [SIMD3(0.1, 0.2, 0.3), SIMD3(0.8, 0.6, 0.5), SIMD3(0.5, 0.5, 0.5), SIMD3(0.95, 0.9, 0.2)].allSatisfy {
                let d = GradeMath.apply(a, to: $0) - GradeMath.apply(b, to: $0)
                return max(abs(d.x), abs(d.y), abs(d.z)) < 0.004
            }
        }
        for fields in [[], ["temperature+=0.1", "contrast=0.1"]] {
            _ = try await edits.resetGrade(["video"])
            _ = try await edits.applyLook("cinematic", ["video"], amount: 0.7, library: library)
            if !fields.isEmpty { _ = try await edits.setGrade(["video"], fields: fields) }
            let approved = try video()
            _ = try await edits.saveLook("Mine", from: "video", note: "", replacing: true, library: library)
            _ = try await edits.resetGrade(["video"])
            _ = try await edits.applyLook("mine", ["video"], amount: nil, library: library)
            let again = try video()
            #expect(again.look?.name == "Mine" && same(approved, again) && !same(approved, ColorAdjust()))
            #expect(GradeMath.cube(again) != nil)
        }
    }

    /// Two clips, the second graded: what a control in the panel sets reaches both, and nothing else does.
    private func twoClips() async throws -> (SessionFixture, ProjectSession) {
        let f = try SessionFixture()
        try f.store.mutate(command: "t") { p in
            p.cuts = [Cut(id: "c1", source: p.sources[0].id, in: 0, out: 1), Cut(id: "c2", source: p.sources[0].id, in: 2, out: 3)]
            var other = ColorAdjust(exposure: -0.5, tint: 0.2)
            other.gain = ColorWheel(hue: 40, amount: 0.3)
            other.look = ColorLook.builtIn[0].applied()
            p.cuts[1].adjust = other
            return "two"
        }
        return (f, try await ProjectSession.open(f.dir, watch: false))
    }

    @Test func gradingSeveralClipsKeepsTheirDifferences() async throws {
        let (f, session) = try await twoClips(), both: [GradeTarget] = [.cut("c1"), .cut("c2")]
        let start = try f.store.load().version
        try await session.regrade(GradeChange(both) { $1.gain.level = 0.1 })
        // A look's amount belongs to the clips that have a look.
        try await session.regrade(GradeChange(both) { $1.look?.amount = 0.5 })
        var cuts = try f.store.load().cuts
        #expect(cuts[0].adjust?.gain.level == 0.1 && cuts[0].adjust?.look == nil)
        #expect(cuts[1].adjust?.gain == ColorWheel(hue: 40, amount: 0.3, level: 0.1) && cuts[1].adjust?.exposure == -0.5)
        #expect(cuts[1].adjust?.look?.name == "Clean" && cuts[1].adjust?.look?.amount == 0.5)
        // The first clip has no exposure to reset; the second still must be.
        try await session.regrade(GradeChange(both) { $1.exposure = 0 })
        cuts = try f.store.load().cuts
        #expect(cuts[1].adjust?.exposure == 0 && cuts[1].adjust?.tint == 0.2)
        #expect(try f.store.load().version == start + 3)
    }

    /// Claude grades while the user drags: both edits stay.
    @Test func aDragIsSavedOnTopOfWhatAnAgentJustChanged() async throws {
        let (f, session) = try await twoClips()
        try f.store.mutate(command: "t") { p in p.cuts[0].adjust = ColorAdjust(contrast: 0.4); return "agent" }
        try await session.regrade(GradeChange([.cut("c1"), .cut("gone")]) { $1.exposure = 0.3 })
        #expect(try f.store.load().cuts[0].adjust == ColorAdjust(exposure: 0.3, contrast: 0.4))
        await #expect(throws: PipelineError.self) { try await session.regrade(GradeChange([.cut("gone")]) { $1.exposure = 0.3 }) }
    }

    @Test func aChangeIsDrawnBeforeItIsSaved() async throws {
        let (_, session) = try await twoClips(), content = await session.content
        let change = GradeChange([.cut("c2"), .video]) { $1.contrast = 0.2 }
        var timeline = content.timeline
        change.apply(to: &timeline)
        #expect(timeline.segments[0].adjust == nil && timeline.segments[1].adjust?.contrast == 0.2 && timeline.segments[1].adjust?.exposure == -0.5)
        #expect(timeline.grade?.contrast == 0.2)
        let once = timeline
        change.apply(to: &timeline)
        #expect(timeline == once && timeline.ungraded == content.timeline.ungraded)
        #expect(change.grades(in: content).count == 2 && GradeChange([.cut("c1")]) { $1.contrast = 0 }.grades(in: content).isEmpty)
    }

    /// Turning a look down to nothing must leave its slider there to turn it up again.
    @Test func aLookAtZeroStays() async throws {
        let (f, session) = try await twoClips()
        try await session.regrade(GradeChange([.cut("c1")]) { $1.look = ColorLook.builtIn[1].applied(amount: 0) })
        #expect(try f.store.load().cuts[0].adjust?.look?.name == "Cinematic")
        try await session.regrade(GradeChange([.cut("c1")]) { $1 = ColorAdjust() })
        #expect(try f.store.load().cuts[0].adjust == nil)
    }

    @Test func aSavedLookIsNotReplacedSilently() throws {
        let f = try SessionFixture()
        let library = LookLibrary(paths: EditDayPaths(home: f.dir.appendingPathComponent("home"), userHome: f.dir))
        try library.save(name: "Mine", grade: ColorAdjust(exposure: 1))
        #expect(throws: PipelineError.self) { try library.save(name: "mine!", grade: ColorAdjust(exposure: 0.5)) }
        #expect(throws: PipelineError.self) { try library.save(name: "None", grade: ColorAdjust(exposure: 0.5)) }
        #expect(library.saved(named: "MINE")?.grade.exposure == 1)
        try library.save(name: "Mine", grade: ColorAdjust(exposure: 0.5), replacing: true)
        #expect(library.saved.map(\.grade.exposure) == [0.5])
    }

    /// The fixture's footage is not a real video.
    @Test func unreadableClipsAreSaidSo() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        await #expect(throws: PipelineError.self) { _ = try await edits.autoGrade(["clips"]) }
        await #expect(throws: PipelineError.self) { _ = try await edits.copyGrade("clips", ["video"]) }
    }

    @Test func onlyAGradeChangeCanSkipARebuild() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        let plain = try await edits.open().content
        _ = try await edits.setGrade(["V1:c1", "video"], fields: ["exposure=0.5"])
        let graded = try await edits.open().content
        #expect(graded.differsOnlyInGrades(from: plain) && !graded.differsOnlyInGrades(from: graded))
        try f.store.mutate(command: "t") { p in p.cuts[0].out = 3; return "trim" }
        #expect(!(try await edits.open().content).differsOnlyInGrades(from: graded))
    }

    @Test(.enabled(if: hasFFmpeg)) func measuresCorrectsAndDrawsASheet() async throws {
        let f = try SessionFixture(video: true), edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.setGrade(["V1:c1"], fields: ["exposure=0.5", "gamma.level=0.1"])
        let report = try await edits.gradeReport()
        #expect(report.groups.count == 1 && report.unread.isEmpty && report.humanLines.count <= 5)
        let group = try #require(report.groups.first)
        #expect(try #require(group.graded).mid > group.source.mid)
        _ = try await edits.autoGrade(["clips"])
        #expect(try f.store.load().cuts[0].adjust?.gamma.level == 0.1)
        for looks in [false, true] {
            let sheet = try await edits.gradeSheet(["clips"], looks: looks)
            #expect(FileManager.default.fileExists(atPath: sheet.url.path))
        }
        await #expect(throws: PipelineError.self) { _ = try await edits.autoGrade(["video"]) }
    }

    /// The user picks what the look is on: footage has it unless left out, a photo only when asked.
    @Test func theVideoGradeCanBeKeptOffClips() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        let photo = try #require(try await edits.addCutaway(file: AgentEditsTests.picture(in: f.dir), at: 1, lane: 0, mediaIn: 0, duration: 1, name: nil).id)
        _ = try await edits.setGrade(["video"], fields: ["exposure=0.5"])
        let plain = try await edits.open().content
        #expect(plain.gradeClips.map(\.takesVideoGrade) == [true, false])
        // The fixture has no written cuts, so this writes its one implied clip down.
        _ = try await edits.useVideoGrade(false, ["V1:c1"])
        _ = try await edits.useVideoGrade(true, [photo])
        var project = try f.store.load()
        #expect(project.cuts[0].videoGrade == false && project.cutaways[0].videoGrade == true && project.grade?.exposure == 0.5)
        let chosen = try await edits.open().content
        #expect(chosen.gradeClips.map(\.takesVideoGrade) == [false, true] && chosen.differsOnlyInGrades(from: plain))
        #expect(try await edits.useVideoGrade(false, ["V1:c1"]).lines[0].contains("nothing changed"))
        // Resetting a grade does not undo the choice; choosing the default leaves nothing behind.
        _ = try await edits.resetGrade(["clips"])
        #expect(try f.store.load().cuts[0].videoGrade == false)
        _ = try await edits.useVideoGrade(true, ["V1:c1"])
        _ = try await edits.useVideoGrade(false, [photo])
        project = try f.store.load()
        #expect(project.cuts[0].videoGrade == nil && project.cutaways[0].videoGrade == nil)
        await #expect(throws: PipelineError.self) { _ = try await edits.useVideoGrade(false, ["video"]) }
    }

    /// A look moved to the timeline must not also stay on the clip, where it would be drawn twice.
    @Test func aLookMovesFromClipsToTheTimelineInOneStep() async throws {
        let (f, session) = try await twoClips()
        try f.store.mutate(command: "t") { p in
            p.cuts.append(Cut(id: "c3", source: p.sources[0].id, in: 4, out: 5))
            p.cuts[2].videoGrade = false
            p.cuts[2].adjust = ColorAdjust(exposure: 0.1)
            p.cuts[2].adjust?.look = ColorLook.builtIn[2].applied()
            p.grade = ColorAdjust(contrast: 0.1)
            return "three"
        }
        let before = try f.store.load(), clips = try await AgentEdits(projectDir: f.dir).open().content.gradeClips
        try await session.regrade(.lookOnTimeline(ColorLook.builtIn[1].applied(amount: 0.6), clips: clips))
        let after = try f.store.load()
        #expect(after.version == before.version + 1)
        #expect(after.grade?.look?.name == "Cinematic" && after.grade?.look?.amount == 0.6 && after.grade?.contrast == 0.1)
        #expect(after.cuts[1].adjust?.look == nil && after.cuts[1].adjust?.exposure == -0.5 && after.cuts[1].adjust?.tint == 0.2)
        #expect(after.cuts[2] == before.cuts[2])
        #expect(try HistoryService(projectDir: f.dir).undo().project.sameContent(as: before))
    }
}
