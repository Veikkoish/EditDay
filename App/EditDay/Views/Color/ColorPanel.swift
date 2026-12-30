import EditDayCore
import EditDayPipeline
import SwiftUI

/// The Colors view: what is graded, scopes, looks, then the tools in the order they are drawn.
struct ColorPanel: View {
    let project: ProjectModel
    @Bindable var color: ColorModel
    var scrollable = true
    @State private var naming = false
    @State private var lookName = ""
    /// The saved look that the name typed would replace.
    @State private var replacing: ColorLook?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if color.canGrade {
                if scrollable { ScrollView { tools } } else { Color.clear.overlay(alignment: .top) { tools }.clipped() }
            } else {
                Text("Add footage to grade it.").font(.callout).foregroundStyle(.secondary).padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background { if scrollable { GradeFollower(project: project, color: color) } }
        .onAppear { color.retarget(); color.drawLooks(again: true) }
        .onDisappear {
            color.end()  // a drag cut short by the panel closing never ends by itself
            color.bypass = false  // never leave the preview ungraded with nothing saying so
        }
        .alert("Save Look", isPresented: $naming) {
            TextField("Name", text: $lookName)
            Button("Save") {
                if let old = color.savedLook(named: lookName) {
                    Task { replacing = old }  // after this alert has gone
                } else { color.saveLook(named: lookName); lookName = "" }
            }
            Button("Cancel", role: .cancel) { lookName = "" }
        } message: { Text("It will be available in every project.") }
        .confirmationDialog("Replace the look “\(replacing?.name ?? "")”?", isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } })) {
            Button("Replace", role: .destructive) { color.saveLook(named: lookName); lookName = "" }
            Button("Cancel", role: .cancel) { lookName = "" }
        } message: { Text("Videos that use it keep their colors.") }
        .uiTestID("color-panel")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                SegmentedBar(options: ColorModel.Scope.allCases, selection: $color.scope, label: { $0.rawValue }, help: { $0.help }, horizontalPadding: 8)
                Spacer(minLength: 0)
                ToolbarButton("wand.and.stars", help: color.scope == .video ? "Auto correct every clip: exposure and white balance" : "Auto correct exposure and white balance",
                              enabled: color.canGrade && !color.correcting) { color.auto() }
                ToolbarButton(color.bypass ? "eye.slash" : "eye", help: "Compare with the ungraded picture (⇧⌘D)", active: color.bypass) { color.bypass.toggle() }
                more
            }
            HStack(spacing: 8) {
                Text(subject).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if scrollable { ShowClipButton(color: color) }
            }
            if color.offersVideoGrade {
                HStack(spacing: 8) {
                    let added = color.fromVideo(on: color.targets)
                    VideoGradeToggle(color: color, targets: color.targets) {
                        Text(added.map { "Video grade: \($0)" } ?? "Use the Video grade").font(.caption).lineLimit(1).truncationMode(.tail)
                    }
                    .help(added.map { "The whole video has \($0). Untick to keep it off this." } ?? "Draw the grade of the whole video on this too")
                    Spacer(minLength: 0)
                    if added != nil {
                        Button("Edit") { color.scope = .video }.buttonStyle(.link).font(.caption).help("Change the grade of the whole video")
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder private var more: some View {
        if scrollable {
            Menu {
                Button("Copy Grade") { color.copy() }
                Button("Paste Grade") { color.paste() }.disabled(color.copied == nil)
                Button("Apply to All Clips") { color.applyToAllClips() }.disabled(color.scope == .video || color.targets.isEmpty)
                Divider()
                Button("Save as Look…") { naming = true }.disabled(color.draft.isIdentity)
                Divider()
                Button("Reset Grade", role: .destructive) { color.reset() }.disabled(!color.any { !$0.isIdentity || $0.look != nil || $0.lut != nil })
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 28, height: 24)
            .disabled(!color.canGrade)
            .help("Copy, paste, save or reset the grade")
            .accessibilityLabel("Grade actions")
        } else {
            ToolbarButton("ellipsis.circle", help: "Grade actions") {}
        }
    }

    private var subject: String {
        if color.correcting { return "Measuring…" }
        if color.bypass { return "Showing the ungraded picture" }
        if let notice = color.notice { return notice }
        guard let clip = color.clip else { return "No clip yet" }
        switch color.scope {
        case .video: return color.videoGradeReach
        case .footage: return "\(clip.name) · \(color.targets.count) clip\(color.targets.count == 1 ? "" : "s")"
        case .clip:
            return color.targets.count > 1 ? "\(color.targets.count) clips selected"
                : "\(clip.name) · \(TimeLabel.format(clip.start))–\(TimeLabel.format(clip.end))"
        }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 0) {
            if color.scope == .video {
                ColorSection("Applies To", key: "applies") { VideoGradeFiles(color: color, still: !scrollable) }
            }
            ColorSection("Scopes", key: "scopes") { ColorScopes(color: color, still: !scrollable) }
            ColorSection("Looks", key: "looks", changed: color.any { $0.look != nil }, reset: { color.change { $0.look = nil } }) {
                LookPicker(color: color, still: !scrollable)
            }
            // Remove is there for the LUT shown; Reset only for one on another of the clips graded together.
            ColorSection("LUT", key: "lut", changed: color.draft.lut == nil && color.any { $0.lut != nil },
                         reset: { color.change { $0.lut = nil } }) { LUTControls(color: color) }
            numbers("Light", "light", GradeField.light)
            numbers("Color", "color", GradeField.color)
            ColorSection("Wheels", key: "wheels", changed: color.any { ![$0.lift, $0.gamma, $0.gain].allSatisfy(\.isIdentity) },
                         reset: { color.change { $0.lift = ColorWheel(); $0.gamma = ColorWheel(); $0.gain = ColorWheel() } }) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(GradeField.wheels, id: \.key) { wheel in
                        GradeWheel(title: wheel.title, wheel: color.draft[keyPath: wheel.path],
                                   onColor: { hue, amount in color.drag { $0[keyPath: wheel.path].hue = hue; $0[keyPath: wheel.path].amount = amount } },
                                   onLevel: { new in color.drag { $0[keyPath: wheel.path].level = new } }, onEnd: color.end)
                    }
                }
            }
            ColorSection("Curves", key: "curves", changed: color.any { !$0.curves.isIdentity }, reset: { color.change { $0.curves = ColorCurves() } }) {
                GradeCurve(curves: color.draft.curves, onChange: { path, new in color.drag { $0.curves[keyPath: path] = new } }, onEnd: color.end)
            }
            numbers("Detail", "detail", GradeField.detail)
        }
    }

    private func numbers(_ title: String, _ key: String, _ fields: [GradeField.Number]) -> some View {
        ColorSection(title, key: key, changed: color.any { grade in fields.contains { abs(grade[keyPath: $0.path]) > 1e-6 } },
                     reset: { color.change { grade in for field in fields { grade[keyPath: field.path] = 0 } } }) {
            VStack(spacing: 0) {
                ForEach(fields) { field in
                    GradeSlider(title: field.title, value: color.draft[keyPath: field.path], range: field.range, ends: Self.ends[field.key], inStops: field.key == "exposure",
                                onChange: { new in color.drag { $0[keyPath: field.path] = new } }, onEnd: color.end)
                        .id("\(field.key) \(color.subject)")
                }
            }
        }
    }

    private static let ends: [String: (Color, Color)] = [
        "temperature": (.blue, .orange), "tint": (.green, .pink),
    ]
}

/// The way back to a clip the preview does not show. Reads the playhead, so it is apart too.
private struct ShowClipButton: View {
    let color: ColorModel

    var body: some View {
        if color.isOffscreen {
            Button("Show") { color.showClip() }.buttonStyle(.link).font(.caption).help("Move the playhead to this clip")
        }
    }
}

/// Keeps the panel on the clip at the playhead. Apart, so that playback redraws this and not the panel.
private struct GradeFollower: View {
    let project: ProjectModel
    let color: ColorModel

    var body: some View {
        Color.clear
            .onChange(of: project.playback.time) { color.retarget() }
            .onChange(of: project.timeline.selection) { color.retarget() }
            .onChange(of: project.playback.isPlaying) { if !project.playback.isPlaying { color.drawLooks() } }
    }
}

/// A group that folds, remembers it, and shows whether anything in it is set.
struct ColorSection<Content: View>: View {
    let title: String
    let changed: Bool
    let reset: (() -> Void)?
    @AppStorage private var open: Bool
    private let content: Content

    init(_ title: String, key: String, changed: Bool = false, reset: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.changed = changed; self.reset = reset
        _open = AppStorage(wrappedValue: true, "colorSection-" + key)
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Button { open.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0))
                        Text(title).font(.headline)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if changed, let reset {
                    Button("Reset", action: reset).buttonStyle(.plain).font(.caption).foregroundStyle(Surface.accent).help("Reset \(title)")
                }
            }
            .frame(height: 24)
            if open { content }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Surface.line).frame(height: 1) }
    }
}

struct ColorScopes: View {
    @Bindable var color: ColorModel
    var still = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                SegmentedBar(options: ScopeKind.allCases, selection: $color.scopeKind) { $0.rawValue }
                SegmentedBar(options: ScopeKind.allCases, selection: $color.scopeKind, label: { Self.short[$0] ?? $0.rawValue })
            }
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Color.black)
                if let image = color.scopeImage {
                    if color.scopeKind == .vectorscope {
                        Image(decorative: image, scale: 1).resizable().aspectRatio(1, contentMode: .fit)
                    } else {
                        Image(decorative: image, scale: 1).resizable()
                    }
                }
                Canvas { context, size in
                    if color.scopeKind == .vectorscope { Self.targets(context, size) } else if color.scopeKind != .histogram { Self.levels(context, size) }
                }
            }
            .frame(height: color.scopeKind == .vectorscope ? 176 : 128)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(color.scopeKind.rawValue) scope")
        }
        .onAppear { if !still { color.scopes(shown: true) } }
        .onDisappear { if !still { color.scopes(shown: false) } }
    }

    private static let short: [ScopeKind: String] = [.waveform: "Wave", .parade: "Parade", .vectorscope: "Vector", .histogram: "Histo"]

    private static func levels(_ context: GraphicsContext, _ size: CGSize) {
        for i in 0...4 {
            let y = min(size.height - 0.5, max(0.5, size.height * Double(i) / 4))
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(.white.opacity(0.15)))
        }
    }

    /// Boxes for the 75% colour bars, and the line skin falls on whatever its tone.
    private static func targets(_ context: GraphicsContext, _ size: CGSize) {
        let side = min(size.width, size.height), center = CGPoint(x: size.width / 2, y: size.height / 2)
        context.stroke(Path(ellipseIn: CGRect(x: center.x - side * 0.48, y: center.y - side * 0.48, width: side * 0.96, height: side * 0.96)),
                       with: .color(.white.opacity(0.15)))
        for (r, g, b, color) in [(0.75, 0.0, 0.0, Color.red), (0.75, 0, 0.75, .purple), (0, 0, 0.75, .blue), (0, 0.75, 0.75, .cyan),
                                 (0, 0.75, 0, .green), (0.75, 0.75, 0, .yellow)] {
            let (x, y) = ScopePlot.chroma(r, g, b)
            context.stroke(Path(CGRect(x: center.x + x * side - 4, y: center.y - y * side - 4, width: 8, height: 8)), with: .color(color.opacity(0.7)))
        }
        let skin = 123.0 * .pi / 180
        context.stroke(Path { $0.move(to: center); $0.addLine(to: CGPoint(x: center.x + cos(skin) * side * 0.45, y: center.y - sin(skin) * side * 0.45)) },
                       with: .color(.white.opacity(0.35)))
    }
}

struct LookPicker: View {
    let color: ColorModel
    var still = false
    @State private var deleting: ColorLook?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if still { Color.clear.frame(height: 128).overlay(alignment: .leading) { tiles.fixedSize() }.clipped() }
            else { ScrollView(.horizontal, showsIndicators: false) { tiles } }
            if let look = color.lookFromVideo {
                Text("\(look.name) is on the whole video. A look chosen here is drawn under it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let look = color.draft.look {
                GradeSlider(title: "Amount", value: look.amount, range: 0...1, origin: 0, reset: 1,
                            onChange: { new in color.drag { $0.look?.amount = new } }, onEnd: color.end)
                    .id("\(look.name) \(color.subject)")
                if color.scope != .video {
                    Button("Apply to Timeline") { color.applyToTimeline(look) }
                        .help("Move this look to the whole video. Corrections on each clip stay.")
                }
            }
        }
        .confirmationDialog("Delete the look “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { look in
            Button("Delete", role: .destructive) { color.removeLook(look) }
        } message: { _ in Text("This cannot be undone. Videos that use it keep their colors.") }
    }

    private var tiles: some View {
        HStack(spacing: 8) {
            ForEach(color.looks) { look in
                let chosen = color.draft.look?.name == look.name, onVideo = !chosen && color.lookFromVideo?.name == look.name
                Button { color.toggleLook(look) } label: {
                    VStack(spacing: 4) {
                        Group {
                            if let image = color.lookImages[look.id] {
                                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                            } else { Surface.raised }
                        }
                        .frame(width: 72, height: 100).clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(chosen ? Surface.accent : .clear, lineWidth: 2))
                        .overlay {
                            if onVideo { RoundedRectangle(cornerRadius: 4).strokeBorder(Surface.accent, style: StrokeStyle(lineWidth: 2, dash: [4, 4])) }
                        }
                        Text(look.name).font(.caption).foregroundStyle(chosen ? Surface.accent : .secondary).lineLimit(1).frame(width: 72)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(look.note.isEmpty ? look.name : look.note.prefix(1).uppercased() + look.note.dropFirst())
                .accessibilityLabel(onVideo ? "\(look.name), on the whole video" : look.name)
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .contextMenu {
                    Button("Apply to Timeline") { if let applied = color.bring(look) { color.applyToTimeline(applied) } }
                    if color.isSaved(look) { Button("Delete Look…", role: .destructive) { deleting = look } }
                }
            }
        }
    }
}
