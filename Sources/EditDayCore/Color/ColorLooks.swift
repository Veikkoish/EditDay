import Foundation

/// A named style: a grade meant to sit over corrected clips, usually on the whole video.
public struct ColorLook: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    /// One line on what it does, for the user and the agent.
    public var note: String
    public var grade: ColorAdjust
    public var id: String { Self.slug(name) }

    public init(name: String, note: String = "", grade: ColorAdjust) { self.name = name; self.note = note; self.grade = grade }

    public static func slug(_ name: String) -> String {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
    }

    private static func make(_ name: String, _ note: String, _ edit: (inout ColorAdjust) -> Void) -> ColorLook {
        var grade = ColorAdjust()
        edit(&grade)
        return ColorLook(name: name, note: note, grade: grade)
    }

    /// The looks that ship with EditDay. Restrained on purpose: skin stays believable at full amount.
    public static let builtIn: [ColorLook] = [
        make("Clean", "neutral, a little more depth and color") {
            $0.contrast = 0.15; $0.vibrance = 0.18; $0.whites = 0.1; $0.blacks = -0.1
        },
        make("Cinematic", "teal shadows, warm highlights, soft roll-off") {
            $0.contrast = 0.22; $0.saturation = -0.1; $0.highlights = -0.2; $0.vignette = 0.2
            $0.lift = ColorWheel(hue: 200, amount: 0.16); $0.gamma = ColorWheel(hue: 25, amount: 0.04); $0.gain = ColorWheel(hue: 35, amount: 0.1)
        },
        make("Warm Film", "golden, gentle contrast, lifted blacks") {
            $0.contrast = 0.1; $0.saturation = -0.06; $0.temperature = 0.18; $0.highlights = -0.15
            $0.lift = ColorWheel(hue: 25, amount: 0.05, level: 0.1); $0.gain = ColorWheel(hue: 42, amount: 0.07)
        },
        make("Cool Tech", "crisp and slightly blue, for benches and boards") {
            $0.contrast = 0.2; $0.temperature = -0.14; $0.vibrance = 0.1; $0.whites = 0.15
            $0.lift = ColorWheel(hue: 220, amount: 0.08)
        },
        make("Soft Matte", "low contrast, faded blacks, muted") {
            $0.contrast = -0.12; $0.saturation = -0.18; $0.highlights = -0.15; $0.lift = ColorWheel(level: 0.2)
        },
        make("Punchy", "strong contrast and color, for thumbnails and products") {
            $0.contrast = 0.35; $0.vibrance = 0.35; $0.saturation = 0.05; $0.whites = 0.2; $0.blacks = -0.2
        },
        make("Moody", "dark, deep shadows, restrained color") {
            $0.exposure = -0.25; $0.contrast = 0.3; $0.saturation = -0.22; $0.highlights = -0.2; $0.vignette = 0.35
            $0.lift = ColorWheel(hue: 210, amount: 0.1)
        },
        make("Mono", "black and white with contrast") { $0.saturation = -1; $0.contrast = 0.28 },
    ]

    /// Finds a look by name or slug, ignoring case.
    public static func named(_ name: String, in looks: [ColorLook]) -> ColorLook? { looks.first { $0.id == slug(name) } }

    public func applied(amount: Double = 1) -> AppliedLook { AppliedLook(name: name, amount: amount, grade: grade) }
}
