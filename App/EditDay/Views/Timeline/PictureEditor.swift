import EditDayCore
import EditDayPipeline
import SwiftUI

/// Camera and highlights of a photo or video overlay. Both are edited on one small picture; every gesture works on a
/// draft and commits once on release, from the state it started on.
struct PictureEditor: View {
    let model: ProjectModel
    let cutaway: Cutaway
    var still = false
    /// Fixed playhead, for snapshots.
    var now: Double?
    @State private var image: CGImage?
    @State private var camera: CameraDraft?
    @State private var marks: MarksDraft?
    @State private var selectedMark: String?
    /// The view the last preset was built around, so trying another one keeps the framing.
    @State private var presetFocus: CameraView?

    struct CameraDraft {
        let base: EditBase
        let context: CameraContext
        let origin: CameraView
        var view: CameraView
    }

    struct MarksDraft {
        let base: EditBase
        let origin: [PictureHighlight]
        var marks: [PictureHighlight]
    }

    init(model: ProjectModel, cutaway: Cutaway, still: Bool = false, now: Double? = nil) {
        self.model = model; self.cutaway = cutaway; self.still = still; self.now = now
        _selectedMark = State(initialValue: still ? cutaway.highlights?.first?.id : nil)
    }

    var body: some View {
        if let context = model.cameraContext(id: cutaway.id, now: now) {
            let picture = (image ?? OverlayPicture.ready(cutaway, in: model.directory))
                .map { OverlayPicture.cropped($0, to: context.crop) }
            let aspect = picture.map { Double($0.width) / Double(max(1, $0.height)) } ?? 1
            let shown = marks?.marks ?? context.highlights
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Camera").font(.headline)
                    CameraPresetRow(selected: selectedPreset(context), isStill: context.keys.isEmpty,
                                    canMove: context.editing.visibleRange != nil) { apply($0, context: context) }
                    if let picture {
                        PictureMap(picture: picture, view: (camera?.view ?? context.view).clamped(pictureAspect: aspect, frameAspect: context.frameAspect),
                                   frameAspect: context.frameAspect,
                                   stops: CameraKeyframeEditing.stops(context.editing.visible(context.keys)),
                                   localTime: context.localTime, canLook: context.canLook, marks: shown,
                                   marksTime: context.editing.clip.offset, selectedMark: $selectedMark,
                                   seek: { seek(toLocal: $0, context: context) },
                                   look: { look(by: $0, context: context, aspect: aspect) }, endLook: finishCamera,
                                   moveMark: { edit($0, context: context, $1) }, endMark: finishMarks)
                    } else {
                        Text("No preview of this file.").font(.caption).foregroundStyle(.secondary)
                    }
                    cameraControls(context, aspect: aspect)
                }
                Divider()
                HighlightList(clock: MarkClock(localTime: context.localTime, outputTime: context.editing.outputTime), marks: shown, selected: $selectedMark, still: still,
                              add: { add($0, context: context, aspect: aspect) },
                              change: { edit($0, context: context, $1) }, commit: finishMarks,
                              delete: { id in
                                  save(context.highlights.filter { $0.id != id }, base: model.base)
                              },
                              setColor: { saveColor($1, of: $0) })
            }
            .disabled(model.timeline.committing || model.timeline.isLocked(.graphic(cutaway.id)))
            .task(id: "\(cutaway.asset ?? "")\(cutaway.mediaOffset)") {
                image = await OverlayPicture.load(cutaway, in: model.directory)
            }
            // The draft stays on screen until the edit has landed, so nothing jumps back in between.
            .onChange(of: model.timeline.committing) { _, committing in
                if !committing { camera = nil; marks = nil }
            }
            .onChange(of: model.base) { camera = nil; marks = nil }
            .onChange(of: selectedMark) { _, id in
                model.timeline.openMark = id.map { EditorUIState.Mark(clip: cutaway.id, id: $0) }
            }
            .onDisappear {
                if model.timeline.openMark?.clip == cutaway.id { model.timeline.openMark = nil }
            }
        }
    }

    // MARK: - Camera

    private func cameraControls(_ context: CameraContext, aspect: Double) -> some View {
        let view = camera?.view ?? context.view
        return VStack(alignment: .leading, spacing: 8) {
            InspectorSlider(title: "Zoom", value: log2(view.zoom), range: log2(0.5)...log2(12),
                            text: String(format: "%.1f×", view.zoom), still: still,
                            change: { value in look(context) { $0.zoom = pow(2, value) } }, end: finishCamera)
                .disabled(!context.canLook)
            InspectorSlider(title: "Turn", value: view.rotation, range: -15...15,
                            text: String(format: "%.1f°", view.rotation), still: still,
                            change: { value in look(context) { $0.rotation = value } }, end: finishCamera)
                .disabled(!context.canLook)
            KeyframeControls(times: context.times, now: now ?? model.playback.time, grid: model.timeline.frames,
                canInsert: context.localTime != nil, interpolation: context.leaving.map { context.keys[$0].interpolation },
                insertOrRemove: { model.toggleCameraStop(context) },
                seek: { model.timeline.seekFrame(model.timeline.frames.frame(at: $0)) },
                setInterpolation: { value in
                    guard let index = context.leaving else { return }
                    var keys = context.keys
                    keys[index].interpolation = value
                    model.saveCamera(keys, id: cutaway.id, base: model.base)
                }, clear: { model.saveCamera([], id: cutaway.id, base: model.base) }, hasKeys: !context.keys.isEmpty,
                inline: still, noun: "camera stop")
        }
    }

    private func focus(_ context: CameraContext) -> CameraView {
        context.keys.count > 1 ? presetFocus ?? CameraView() : context.view
    }

    private func selectedPreset(_ context: CameraContext) -> CameraPreset? {
        guard context.keys.count > 1, let range = context.editing.visibleRange else { return nil }
        return CameraPreset.allCases.first { $0.keys(over: range, focus: focus(context)) == context.keys }
    }

    private func apply(_ preset: CameraPreset?, context: CameraContext) {
        guard let preset else {
            presetFocus = nil
            if !context.keys.isEmpty { model.saveCamera([], id: cutaway.id, base: model.base) }
            return
        }
        guard let range = context.editing.visibleRange else { return }
        let focus = focus(context)
        presetFocus = focus
        model.saveCamera(preset.keys(over: range, focus: focus), id: cutaway.id, base: model.base)
    }

    private func look(_ context: CameraContext, _ change: (inout CameraView) -> Void) {
        if camera == nil {
            model.playback.pause()
            camera = CameraDraft(base: model.base, context: context, origin: context.view, view: context.view)
        }
        guard var view = camera?.view else { return }
        change(&view)
        camera?.view = view
    }

    /// `shift` is the whole drag so far, in fractions of the picture.
    private func look(by shift: CGSize, context: CameraContext, aspect: Double) {
        look(context) { view in
            // The render keeps the camera on the picture; start from what it shows, or the drag has a dead zone.
            guard let origin = camera?.origin.clamped(pictureAspect: aspect, frameAspect: context.frameAspect) else { return }
            view.x = min(1, max(0, origin.x + shift.width))
            view.y = min(1, max(0, origin.y + shift.height))
            view = view.clamped(pictureAspect: aspect, frameAspect: context.frameAspect)
        }
    }

    private func finishCamera() {
        guard let draft = camera else { return }
        let keys = draft.context.editing.looking(at: draft.view, time: draft.context.localTime, keys: draft.context.keys)
        guard draft.view != draft.origin, keys != draft.context.keys else { camera = nil; return }
        model.saveCamera(keys, id: cutaway.id, base: draft.base)
    }

    private func seek(toLocal time: Double, context: CameraContext) {
        model.timeline.seekFrame(model.timeline.frames.frame(at: context.editing.outputTime(time)))
    }

    // MARK: - Highlights

    private func add(_ shape: PictureHighlight.Shape, context: CameraContext, aspect: Double) {
        let id = "h-" + UUID().uuidString.prefix(8).lowercased()
        let rect = PictureHighlight.centered(shape, in: context.view.clamped(pictureAspect: aspect, frameAspect: context.frameAspect),
                                             pictureAspect: aspect, frameAspect: context.frameAspect)
        let mark = PictureHighlight(id: id, shape: shape, rect: rect, start: context.localTime ?? context.editing.clip.offset,
                                    color: context.highlights.last?.color ?? PictureHighlight.defaultColor)
        model.playback.pause()
        selectedMark = id
        save(context.highlights + [mark], base: model.base)
    }

    /// Changes one mark's draft, always from how it was when the gesture began.
    private func edit(_ id: String, context: CameraContext, _ change: (PictureHighlight) -> PictureHighlight) {
        if marks == nil {
            model.playback.pause()
            marks = MarksDraft(base: model.base, origin: context.highlights, marks: context.highlights)
        }
        guard let draft = marks, let index = draft.origin.firstIndex(where: { $0.id == id }) else { return }
        marks?.marks[index] = change(draft.origin[index])
    }

    private func finishMarks() {
        guard let draft = marks else { return }
        guard draft.marks != draft.origin else { marks = nil; return }
        save(draft.marks, base: draft.base)
    }

    private func save(_ marks: [PictureHighlight], base: EditBase) {
        model.saveHighlights(marks, id: cutaway.id, base: base)
    }

    private func saveColor(_ color: String, of id: String) {
        var marks = model.cameraContext(id: cutaway.id)?.highlights ?? []
        guard let index = marks.firstIndex(where: { $0.id == id }), marks[index].color != color else { return }
        marks[index].color = color
        save(marks, base: model.base)
    }
}

/// One click fills the visible clip with a camera move.
struct CameraPresetRow: View {
    let selected: CameraPreset?
    /// No camera at all.
    let isStill: Bool
    let canMove: Bool
    let apply: (CameraPreset?) -> Void

    var body: some View {
        let all: [CameraPreset?] = [nil] + CameraPreset.allCases
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(0..<2, id: \.self) { row in
                GridRow {
                    ForEach(all.dropFirst(row * 4).prefix(4), id: \.self) { preset in
                        tile(preset)
                    }
                }
            }
        }
    }

    private func tile(_ preset: CameraPreset?) -> some View {
        let isSelected = preset == nil ? isStill : preset == selected
        return HoverTile(title: preset?.title ?? "None", symbol: Self.symbol(preset), selected: isSelected) { apply(preset) }
            .disabled(preset != nil && !canMove)
            .help(preset.map { "\($0.title) over the whole clip" } ?? "Remove the camera move")
    }

    static func symbol(_ preset: CameraPreset?) -> String {
        switch preset {
        case nil: "nosign"
        case .pushIn: "plus.magnifyingglass"
        case .pullOut: "minus.magnifyingglass"
        case .panLeft: "arrow.left"
        case .panRight: "arrow.right"
        case .panUp: "arrow.up"
        case .panDown: "arrow.down"
        case .tabletop: "hand.draw"
        }
    }
}

/// An icon over a short caption, with the hover and selected fills of docs/DESIGN.md.
private struct HoverTile: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.body).frame(height: 16)
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? Surface.accent : .primary)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(selected ? Surface.accent.opacity(0.15) : Color.primary.opacity(hovering ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.15), value: hovering)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Label, slider and value on the inspector's columns. Snapshots draw the track themselves: ImageRenderer has no sliders.
struct InspectorSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let text: String
    var still = false
    var labelWidth: CGFloat = 48
    let change: (Double) -> Void
    let end: () -> Void

    var body: some View {
        let shown = min(range.upperBound, max(range.lowerBound, value))
        HStack(spacing: 8) {
            Text(title).font(.caption).frame(width: labelWidth, alignment: .leading)
            if still {
                GeometryReader { geo in
                    let part = (shown - range.lowerBound) / (range.upperBound - range.lowerBound)
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary).frame(height: 4)
                        Circle().fill(.secondary).frame(width: 12, height: 12).offset(x: (geo.size.width - 12) * part)
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 16)
            } else {
                Slider(value: Binding(get: { shown }, set: { change($0) }), in: range) { if !$0 { end() } }
                    .controlSize(.small).accessibilityLabel(title).accessibilityValue(text)
            }
            Text(text).font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
        }
    }
}
