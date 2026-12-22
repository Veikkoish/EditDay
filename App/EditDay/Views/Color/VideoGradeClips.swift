import EditDayCore
import EditDayPipeline
import SwiftUI

/// A checkbox for whether some clips take the video's grade; a dash when only some of them do.
struct VideoGradeToggle<Label: View>: View {
    let color: ColorModel
    let targets: [GradeTarget]
    @ViewBuilder let label: Label

    var body: some View {
        let taking = color.takingVideoGrade(targets)
        // Two sources that disagree make the dash. A click sets both to the same; the second then changes nothing.
        Toggle(sources: [
            Binding(get: { taking > 0 }, set: { color.useVideoGrade($0, on: targets) }),
            Binding(get: { taking == targets.count }, set: { color.useVideoGrade($0, on: targets) }),
        ], isOn: \.self) { label }
            .toggleStyle(.checkbox)
    }
}

/// What the video's grade is drawn on, file by file.
struct VideoGradeFiles: View {
    let color: ColorModel
    var still = false
    private static let visible = 6, row = 24.0

    var body: some View {
        if color.footage.count > Self.visible {
            // Half a row shows that there is more.
            let height = (Double(Self.visible) + 0.5) * Self.row
            if still { Color.clear.frame(height: height).overlay(alignment: .top) { rows }.clipped() }
            else { ScrollView { rows }.frame(height: height) }
        } else { rows }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(color.footage) { file in
                HStack(spacing: 8) {
                    VideoGradeToggle(color: color, targets: file.targets) {
                        Text(file.name).font(.callout).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if file.targets.count > 1 {
                        let taking = color.takingVideoGrade(file.targets)
                        Text(taking == 0 || taking == file.targets.count ? "\(counted(file.targets.count, "clip"))" : "\(taking) of \(file.targets.count) clips")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                    }
                }
                .frame(height: Self.row)
                .help(file.name)
            }
        }
    }
}
