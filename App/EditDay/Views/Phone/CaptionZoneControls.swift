import EditDayCore
import SwiftUI

/// Navigate the captions that need attention in the selected social preview.
struct CaptionZoneControls: View {
    let model: ProjectModel

    var body: some View {
        if let platform = model.previewMode.platformID {
            let count = model.captionViolations[platform]?.count ?? 0
            HStack(spacing: 8) {
                Button {
                    model.visitCaptionViolation(for: platform, forward: false)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(count == 0)
                .accessibilityLabel("Previous caption outside safe zones")
                Text(model.captionBoundsReady ? "\(counted(count, "caption")) to check" : "Checking captions…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(model.captionBoundsReady ? "\(counted(count, "caption")) outside safe zones" : "Checking captions")
                Button {
                    model.visitCaptionViolation(for: platform, forward: true)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(count == 0)
                .accessibilityLabel("Next caption outside safe zones")
            }
            .buttonStyle(.borderless)
        }
    }
}
