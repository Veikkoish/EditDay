import SwiftUI

struct QuickStartGuide: View {
    let dismiss: () -> Void
    var setup: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Make your first edit").font(.title3.bold())
            Text("1. Import footage with ⌘I.\n2. Transcribe locally in the Transcript panel.\n3. Select words and press Delete to cut.\n4. Drag media to V1 to insert, or V2 to overlay.\n5. Export with ⌘R; ⌘Z undoes your last edit.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let setup {
                    Button("Set Up Defaults…", action: setup)
                } else {
                    Text("⌘/ shows all shortcuts.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Got It", action: dismiss)
            }
        }
        .padding(18).frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 12)
    }
}
