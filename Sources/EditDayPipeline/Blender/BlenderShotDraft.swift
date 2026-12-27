import EditDayCore
import Foundation

/// Changes to a Blender shot that are being tried out: nothing is saved until it is rendered. Nil = as the shot is.
public struct BlenderShotDraft: Equatable, Sendable {
    public var quality: String?
    public var samples: Int?
    public var light: Double?
    public var zoom: Double?
    public var background: String?
    public init() {}

    /// The draft on top of `recipe`, as an editor shows it.
    public struct Values: Equatable, Sendable {
        public var quality: String
        public var samples: Int
        public var light: Double
        public var zoom: Double
        public var background: String
        public var step: Int
    }

    public func values(_ recipe: BlenderRecipe) -> Values {
        let quality = quality ?? recipe.quality
        let same = quality == recipe.quality, standard = BlenderQuality.all.first { $0.name == quality }
        return Values(quality: quality, samples: samples ?? (same ? recipe.samples : standard?.samples ?? recipe.samples),
                      light: light ?? recipe.values["light"]?.doubleValue ?? 1, zoom: zoom ?? recipe.values["zoom"]?.doubleValue ?? 1,
                      background: background ?? recipe.background, step: same ? recipe.step : standard?.step ?? recipe.step)
    }

    /// Only what differs from `recipe`, so an unchanged setting never makes it another shot.
    public func request(_ id: String, recipe: BlenderRecipe) -> BlenderShots.RenderRequest {
        var request = BlenderShots.RenderRequest(id: id)
        let now = BlenderShotDraft().values(recipe), wanted = values(recipe)
        if wanted.light != now.light { request.settings.append("light=\(wanted.light)") }
        if wanted.zoom != now.zoom { request.settings.append("zoom=\(wanted.zoom)") }
        if wanted.background != now.background { request.background = wanted.background }
        // A changed picture without a quality would become a draft.
        if wanted.quality != now.quality || !request.settings.isEmpty || request.background != nil { request.quality = wanted.quality }
        let standard = request.quality.flatMap { name in BlenderQuality.all.first { $0.name == name }?.samples } ?? now.samples
        if wanted.samples != standard { request.samples = wanted.samples }
        return request
    }

    /// For one frame, which always takes the quality and samples shown.
    public func frameRequest(_ id: String, recipe: BlenderRecipe) -> BlenderShots.RenderRequest {
        var request = request(id, recipe: recipe)
        let wanted = values(recipe)
        (request.quality, request.samples) = (wanted.quality, wanted.samples)
        return request
    }

    /// The most the whole shot takes, in seconds, from one frame made with the same values. That time includes starting
    /// Blender, so it is really less.
    public func longest(_ recipe: BlenderRecipe, fps: Double, frameSeconds: Double) -> Double {
        (recipe.duration * fps / Double(max(1, values(recipe).step))).rounded(.up) * frameSeconds
    }
}

extension BlenderShots {
    /// The model file of a shot.
    public func model(of recipe: BlenderRecipe) -> URL { url(recipe.blend) }
}
