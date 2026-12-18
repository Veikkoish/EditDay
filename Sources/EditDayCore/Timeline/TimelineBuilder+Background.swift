import Foundation

extension TimelineBuilder {
    /// The render background of `project`: nil unless the layout is cutout and a known-kind background with an asset
    /// is set (a motion background has no asset until it was rendered once). An invalid crop is ignored.
    static func background(of project: Project) -> RenderTimeline.Background? {
        guard project.layout == .cutout, let b = project.typedBackground, let kind = b.knownKind,
              let asset = b.asset, !asset.isEmpty else { return nil }
        let crop = RenderTimeline.Cutaway(id: "background", kind: kind.rawValue, asset: asset, outputStart: 0,
                                          outputEnd: 0, crop: b.crop).validCrop
        return RenderTimeline.Background(kind: kind, asset: asset, crop: kind == .motion ? nil : crop,
                                         loops: kind != .image)
    }
}
