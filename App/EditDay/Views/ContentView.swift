import EditDayCore
import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack(spacing: 8) {
            Text("EditDay")
                .font(.largeTitle.bold())
            Text("No project open")
                .foregroundStyle(.secondary)
            Text(EditDayCoreModule.name)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(minWidth: 480, minHeight: 320)
        .padding()
    }
}
