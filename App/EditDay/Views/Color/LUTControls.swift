import EditDayCore
import SwiftUI

/// An imported LUT: drawn after the corrections, under the look.
struct LUTControls: View {
    let color: ColorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let lut = color.draft.lut {
                HStack(spacing: 8) {
                    Text(lut.name).font(.callout).lineLimit(1).truncationMode(.middle).help(lut.name)
                    Spacer(minLength: 0)
                    Button("Replace…") { color.chooseLUT() }
                    Button("Remove") { color.change { $0.lut = nil } }
                }
                GradeSlider(title: "Strength", value: lut.amount, range: 0...1, origin: 0, reset: 1,
                            onChange: { new in color.drag { $0.lut?.amount = new } }, onEnd: color.end)
                    .id("\(lut.file) \(color.subject)")
                if !color.lutShows {
                    Label("The LUT file is missing or damaged, so it does not show. Import it again.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Button("Import LUT…") { color.chooseLUT() }
            }
            Text("For normal (Rec.709) footage. A LUT made for log needs log footage.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
