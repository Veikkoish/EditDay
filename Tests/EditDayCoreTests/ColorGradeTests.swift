import Foundation
import Testing
@testable import EditDayCore

@Suite struct ColorGradeTests {
    private func full() -> ColorAdjust {
        var a = ColorAdjust(exposure: 0.5, contrast: 0.2, highlights: -0.3)
        a.vibrance = 0.2; a.vignette = 0.3
        a.lift = ColorWheel(hue: 200, amount: 0.2, level: -0.1)
        a.curves.master = [CurvePoint(0, 0), CurvePoint(0.25, 0.2), CurvePoint(1, 1)]
        a.look = ColorLook.builtIn[1].applied(amount: 0.6)
        return a
    }

    @Test func roundTripsAndKeepsOldFilesSmall() throws {
        let data = try JSONEncoder().encode(full())
        #expect(try JSONDecoder().decode(ColorAdjust.self, from: data) == full())
        // The seven original keys only, as older versions wrote them.
        let old = try JSONDecoder().decode([String: Double].self, from: JSONEncoder().encode(ColorAdjust(exposure: 1)))
        #expect(Set(old.keys) == ["exposure", "contrast", "saturation", "temperature", "tint", "highlights", "shadows"])
        let read: ColorAdjust = try JSONDecoder().decode(ColorAdjust.self, from: Data(#"{"exposure":0.4,"later":1}"#.utf8))
        #expect(read.exposure == 0.4 && read.lift.isIdentity && read.extras["later"] != nil)
    }

    @Test func projectWithoutGradesIsWrittenAsBefore() throws {
        var project = Project.new(id: "p", title: "P")
        project.cuts = [Cut(id: "c1", source: "a", in: 0, out: 1)]
        project.cutaways = [Cutaway(id: "k1", start: .t(0), end: .t(1), kind: .video, asset: "a.mov")]
        let before = String(decoding: try JSONEncoder().encode(project), as: UTF8.self)
        #expect(!before.contains("grade") && !before.contains("adjust"))
        project.grade = full(); project.cutaways[0].adjust = full()
        let after = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(after == project)
        #expect(after.schemaVersion == Project.currentSchemaVersion)
    }

    /// Any single value makes a grade that is kept and drawn.
    @Test func everyValueCounts() throws {
        #expect(ColorAdjust().isIdentity && GradeMath.cube(ColorAdjust()) == nil)
        for text in ["exposure=0.1", "contrast=0.1", "highlights=0.1", "shadows=0.1", "whites=0.1", "blacks=0.1", "temperature=0.1", "tint=0.1",
                     "saturation=0.1", "vibrance=0.1", "lift.amount=0.1", "gamma.level=0.1", "gain.level=-0.1", "curve.red=0,0 0.5,0.6 1,1"] {
            var a = ColorAdjust()
            try GradeField.apply(text, to: &a)
            #expect(!a.isIdentity && !a.clamped.isIdentity && a.changesColor, "\(text)")
            #expect(GradeMath.apply(a, to: SIMD3(0.5, 0.4, 0.3)) != GradeMath.apply(ColorAdjust(), to: SIMD3(0.5, 0.4, 0.3)), "\(text)")
        }
        for text in ["sharpen=0.1", "denoise=0.1", "vignette=0.1"] {
            var a = ColorAdjust()
            try GradeField.apply(text, to: &a)
            #expect(a.hasDetail && !a.isIdentity, "\(text)")
        }
    }

    /// No setting may fold tones over (a darker input must not come out lighter) or leave 0...1.
    @Test func tonesNeverInvert() {
        for value in [-1.0, 1.0] {
            var grades = (GradeField.light + GradeField.color).map { field -> ColorAdjust in
                var a = ColorAdjust()
                a[keyPath: field.path] = value * field.range.upperBound
                return a
            }
            for wheel in GradeField.wheels { var a = ColorAdjust(); a[keyPath: wheel.path] = ColorWheel(hue: 30, amount: 1, level: value); grades.append(a) }
            for a in grades {
                for channel in 0..<3 {
                    let f = GradeMath.tone(a, channel: channel), out = (0...200).map { f(Double($0) / 200) }
                    #expect(zip(out, out.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 }, "\(GradeField.summary(a))")
                    #expect(out.allSatisfy { $0 >= 0 && $0 <= 1 })
                }
            }
        }
    }

    /// Shadows down with blacks up used to turn near-blacks darker than black.
    @Test func tonesNeverInvertWhenCombined() {
        for bits in 0..<81 {
            var a = ColorAdjust(), left = bits
            for key in [\ColorAdjust.shadows, \.highlights, \.blacks, \.whites] { a[keyPath: key] = Double(left % 3 - 1); left /= 3 }
            for contrast in [-1.0, 0, 1] {
                a.contrast = contrast
                let f = GradeMath.tone(a, channel: 0), out = (0...400).map { f(Double($0) / 400) }
                #expect(zip(out, out.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 }, "\(GradeField.summary(a))")
            }
        }
    }

    /// A curve is flat outside its ends, so points on the diagonal that stop short of the corners do change the picture.
    @Test func curveEndsPulledAlongTheDiagonalCount() {
        var a = ColorAdjust()
        a.curves.master = [CurvePoint(0.2, 0.2), CurvePoint(1, 1)]
        #expect(!a.isIdentity && a.clamped.curves.master.count == 2)
        #expect(abs(GradeMath.apply(a, to: SIMD3(0.05, 0.05, 0.05)).x - 0.2) < 1e-6)
        a.curves.master = [CurvePoint(0, 0), CurvePoint(0.5, 0.5), CurvePoint(1, 1)]
        #expect(a.isIdentity && a.clamped.curves.master.isEmpty)
    }

    /// The panel of a clip showed only the clip's own grade, so a look on the whole video seemed not to be there.
    @Test func aClipSaysWhatTheVideoGradeAddsToIt() {
        var video = ColorAdjust()
        video.look = AppliedLook(name: "Cinematic", amount: 0.7, grade: ColorAdjust(contrast: 0.2))
        #expect(GradeField.fromVideo(video, taking: 1, of: 1) == "Cinematic 70%")
        #expect(GradeField.fromVideo(video, taking: 2, of: 3) == "Cinematic 70%, on 2 of 3 clips")
        #expect(GradeField.fromVideo(video, taking: 0, of: 1) == nil)
        #expect(GradeField.fromVideo(nil, taking: 1, of: 1) == nil && GradeField.fromVideo(ColorAdjust(), taking: 1, of: 1) == nil)
    }

    @Test func descriptionIsForPeople() throws {
        var a = ColorAdjust(exposure: 0.3, contrast: -0.12)
        a.lift = ColorWheel(hue: 200, amount: 0.2)
        a.look = ColorLook.builtIn[1].applied(amount: 0.7)
        #expect(GradeField.description(a) == "Exposure +0.3, Contrast -12, Lift, Cinematic 70%")
        #expect(GradeField.description(ColorAdjust()).isEmpty)
        // Hue is a circle.
        a.lift.hue = 350
        try GradeField.apply("lift.hue+=30", to: &a)
        #expect(a.lift.hue == 20)
    }

    @Test func valuesDoWhatTheirNamesSay() {
        let grey = SIMD3(0.4, 0.4, 0.4)
        func out(_ edit: (inout ColorAdjust) -> Void) -> SIMD3<Double> { var a = ColorAdjust(); edit(&a); return GradeMath.apply(a, to: grey) }
        let warm = out { $0.temperature = 0.5 }, tinted = out { $0.tint = 0.5 }, teal = out { $0.lift = ColorWheel(hue: 180, amount: 0.5) }
        #expect(warm.x > warm.z && abs(0.2126 * warm.x + 0.7152 * warm.y + 0.0722 * warm.z - 0.4) < 0.02)
        #expect(tinted.y < tinted.x)
        #expect(teal.z > teal.x && teal.y > teal.x)
        // Exposure keeps white from clipping flat: bright tones stay apart.
        var up = ColorAdjust(exposure: 1)
        let a = GradeMath.apply(up, to: SIMD3(0.85, 0.85, 0.85)).x, b = GradeMath.apply(up, to: SIMD3(0.95, 0.95, 0.95)).x
        #expect(b > a + 0.005)
        up = ColorAdjust(saturation: -1)
        let mono = GradeMath.apply(up, to: SIMD3(0.8, 0.3, 0.1))
        #expect(abs(mono.x - mono.y) < 1e-6 && abs(mono.y - mono.z) < 1e-6)
    }

    @Test func lookAmountBlends() {
        var a = ColorAdjust()
        let rgb = SIMD3(0.6, 0.4, 0.3), look = ColorLook.builtIn.last!
        a.look = look.applied(amount: 1); let full = GradeMath.apply(a, to: rgb)
        a.look = look.applied(amount: 0.5); let half = GradeMath.apply(a, to: rgb)
        #expect(abs(half.x - (full.x + 0.6) / 2) < 1e-4)
        #expect(Set(ColorLook.builtIn.map(\.id)).count == ColorLook.builtIn.count)
        #expect(ColorLook.named("warm film", in: ColorLook.builtIn)?.id == "warm-film")
    }

    @Test func fieldsParseNudgeAndExplainThemselves() throws {
        var a = ColorAdjust(temperature: 0.95)
        try GradeField.apply("temperature+=0.2", to: &a)
        #expect(a.temperature == 1)
        try GradeField.apply("exposure-=0.3", to: &a)
        try GradeField.apply("gain.hue=40", to: &a)
        try GradeField.apply("gain.amount=0.2", to: &a)
        #expect(GradeField.summary(a) == "exposure=-0.3 temperature=1 gain.hue=40 gain.amount=0.2")
        for bad in ["exposure", "exposure=9", "exposure=x", "glow=1", "look.amount=1", "curve=0,0", "gain.width=1"] {
            var b = a
            do { try GradeField.apply(bad, to: &b); Issue.record("accepted \(bad)") } catch { #expect(!error.message.isEmpty) }
        }
    }

    /// Correcting a picture and measuring the result gets closer to the goal, and a good picture is left nearly alone.
    @Test func autoCorrectsWhatIsOff() throws {
        func picture(_ gain: (Double, Double, Double), _ grade: ColorAdjust = ColorAdjust()) throws -> FrameMeasure {
            var bytes: [UInt8] = []
            for i in 0..<400 {
                let v = 0.03 + 0.92 * pow(Double(i) / 399, 1.2)
                let p = GradeMath.apply(grade, to: SIMD3(min(1, v * gain.0), min(1, v * gain.1), min(1, v * gain.2)))
                bytes += [p.x, p.y, p.z].map { UInt8(($0 * 255).rounded()) } + [255]
            }
            return try #require(FrameMeasure(rgba: bytes))
        }
        let dim = (0.5, 0.45, 0.4), before = try picture(dim), fix = GradeAuto.correct(ColorAdjust(), measured: before)
        let after = try picture(dim, fix)
        #expect(before.warnings.contains("dark") && fix.exposure > 0.3 && fix.temperature < 0)
        #expect(after.mid > before.mid + 0.05 && abs(after.warmth) < abs(before.warmth))
        let fine = GradeAuto.correct(ColorAdjust(), measured: try picture((1, 1, 1)))
        #expect(abs(fine.exposure) < 0.2 && abs(fine.temperature) < 0.05)
        // Wheels and looks are the user's.
        var styled = ColorAdjust(); styled.look = ColorLook.builtIn[0].applied(); styled.gamma.level = 0.1
        let kept = GradeAuto.correct(styled, measured: before)
        #expect(kept.look == styled.look && kept.gamma == styled.gamma)
    }

    @Test func curveIsSmoothAndNeverOvershoots() {
        let curve = MonotoneCurve([CurvePoint(0, 0), CurvePoint(0.3, 0.1), CurvePoint(0.35, 0.8), CurvePoint(1, 0.9)])
        let out = (0...100).map { curve.value(at: Double($0) / 100) }
        #expect(zip(out, out.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 } && out.max()! <= 0.9 + 1e-9)
        #expect(abs(curve.value(at: 0.3) - 0.1) < 1e-9)
    }

    @Test func whereTheVideoGradeIsDrawnIsOptional() throws {
        var project = Project.new(id: "p", title: "P")
        project.sources = [Source(id: "a", mediaId: "m", path: "a.mov", role: .talent, duration: 4)]
        project.cuts = [Cut(id: "c1", source: "a", in: 0, out: 1), Cut(id: "c2", source: "a", in: 1, out: 2)]
        project.cutaways = [Cutaway(id: "k1", start: .t(0), end: .t(1), kind: .photo, asset: "a.png")]
        let old = try JSONEncoder().encode(project)
        #expect(!String(decoding: old, as: UTF8.self).contains("videoGrade"))
        #expect(try JSONDecoder().decode(Project.self, from: old) == project)
        project.cuts[0].videoGrade = false; project.cutaways[0].videoGrade = true
        let read = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(read == project && read.schemaVersion == Project.currentSchemaVersion && read.cuts[0].extras.isEmpty)
        // Joining would lose the choice of one of them.
        #expect(throws: (any Error).self) { _ = try PrecisionPicture.apply(.joinPictures(["c1", "c2"]), project: &project) }
    }
}
