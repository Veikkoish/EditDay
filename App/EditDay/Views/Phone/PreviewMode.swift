import EditDayCore

/// What the phone shows: one social app's UI, or the raw 9:16 video.
enum PreviewMode: String, CaseIterable, Identifiable, Sendable {
    case reels, tiktok, shorts, raw

    var id: String { rawValue }

    var label: String {
        switch self {
        case .tiktok: "TikTok"
        case .reels: "Reels"
        case .shorts: "Shorts"
        case .raw: "Raw"
        }
    }

    var platformID: Platform.ID? {
        switch self {
        case .tiktok: .tiktok
        case .reels: .instagram
        case .shorts: .shorts
        case .raw: nil
        }
    }
}
