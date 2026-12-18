import EditDayServices
import SwiftUI

enum MusicProvider: String, Codable, CaseIterable {
    case catalog = "Catalog", local = "Local", youtube = "YouTube", instagram = "Instagram", tiktok = "TikTok"

    var platform: String { rawValue.lowercased() }
    var url: URL? {
        switch self {
        case .local, .catalog: nil
        case .youtube: URL(string: "https://studio.youtube.com/")
        case .instagram: URL(string: "https://www.instagram.com/")
        case .tiktok: URL(string: "https://www.tiktok.com/music")
        }
    }
}

struct MusicReference: Codable, Identifiable, Equatable {
    var id = UUID()
    var file: URL
    var title: String
    var artist = ""
    var category = ""
    var license = ""
    var attribution = ""
    var provider: MusicProvider
    var licensedPlatforms: [String]
}

struct MusicDetails: View {
    @State var item: MusicReference
    let save: (MusicReference) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField("Title", text: $item.title)
            TextField("Artist", text: $item.artist)
            TextField("Category", text: $item.category)
            TextField("License or permission", text: $item.license)
            TextField("Required credits", text: $item.attribution)
            ForEach([MusicProvider.youtube, .instagram, .tiktok], id: \.self) { platform in
                Toggle("Licensed for " + platform.rawValue, isOn: Binding {
                    item.licensedPlatforms.contains(platform.platform)
                } set: { enabled in
                    item.licensedPlatforms.removeAll { $0 == platform.platform }
                    if enabled { item.licensedPlatforms.append(platform.platform) }
                })
            }
            HStack {
                Button("Cancel") { dismiss() }
                Button("Save") { save(item); dismiss() }
                    .disabled(item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              item.license.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || item.licensedPlatforms.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 360)
    }
}
