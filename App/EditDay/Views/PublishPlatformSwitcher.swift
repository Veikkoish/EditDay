import SwiftUI

enum PublishPlatform: String, CaseIterable, Identifiable {
    case youtube = "YouTube", instagram = "Instagram", tiktok = "TikTok"

    /// The one `@AppStorage` key, read by the switcher and by the sheet's Publish button.
    static let key = "publishPlatform"

    var id: String { rawValue }
}

/// Segmented YouTube / Instagram / TikTok picker over the three publish views.
struct PublishPlatformSwitcher: View {
    let youtube: PublishModel
    let instagram: InstagramPublishModel
    let tiktok: TikTokPublishModel
    @AppStorage(PublishPlatform.key) private var platform = PublishPlatform.youtube

    var body: some View {
        VStack(spacing: 12) {
            SegmentedBar(options: PublishPlatform.allCases, selection: $platform) { $0.rawValue }
            switch platform {
            case .youtube: PublishYouTubeView(model: youtube)
            case .instagram: PublishInstagramView(model: instagram)
            case .tiktok: PublishTikTokView(model: tiktok)
            }
        }
    }
}

/// The sheet's primary button on the Publish tab, for whichever platform is selected.
struct PublishPlatformButton: View {
    let youtube: PublishModel
    let instagram: InstagramPublishModel
    let tiktok: TikTokPublishModel
    @AppStorage(PublishPlatform.key) private var platform = PublishPlatform.youtube

    var body: some View {
        switch platform {
        case .youtube:
            Button("Publish") { youtube.publish() }.disabled(!youtube.canPublish)
        case .instagram:
            Button("Publish") { instagram.requestPost() }.disabled(!instagram.canPublish)
        case .tiktok:
            Button("Send to TikTok") { tiktok.publish() }.disabled(!tiktok.canPublish)
        }
    }
}
