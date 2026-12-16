import EditDayCore
import SwiftUI

/// Draws a social app's UI on the phone screen from the platform JSON's overlay rects.
struct PlatformOverlay: View {
    let platform: Platform
    let size: CGSize
    let title: String

    private var unit: CGFloat { size.width / 390 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if platform.id == .instagram {
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                    .frame(width: size.width, height: size.height * 0.24)
                    .offset(y: size.height * (platform.video.rect.maxY - 0.24))
            }
            ForEach(platform.overlays) { overlay in
                let r = overlay.rect
                content(overlay.kind)
                    .frame(width: r.width * size.width, height: r.height * size.height)
                    .offset(x: r.x * size.width, y: r.y * size.height)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .foregroundStyle(.white)
    }

    @ViewBuilder private func content(_ kind: String) -> some View {
        switch kind {
        case "statusBar": statusBar
        case "tabs": tabs
        case "topButton": topButtons
        case "rightColumn": rightColumn
        case "bottomText": bottomText
        case "nav": nav
        default: EmptyView()
        }
    }

    private func font(_ points: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: points * unit, weight: weight)
    }

    private var statusBar: some View {
        HStack {
            Text("9:41").font(font(16, .semibold))
            Spacer()
            HStack(spacing: 5 * unit) {
                Image(systemName: "cellularbars")
                Image(systemName: "wifi")
                Image(systemName: "battery.100percent")
            }
            .font(font(14, .medium))
        }
        .padding(.horizontal, 30 * unit)
    }

    private var tabs: some View {
        HStack(spacing: 18 * unit) {
            Image(systemName: "tv").font(font(20))
            Spacer(minLength: 0)
            Text("Following").font(font(16, .medium)).opacity(0.7)
            VStack(spacing: 3 * unit) {
                Text("For You").font(font(16, .bold))
                Capsule().frame(width: 26 * unit, height: 2.5 * unit)
            }
            Spacer(minLength: 0)
            Image(systemName: "magnifyingglass").font(font(21, .medium))
        }
        .shadow(color: .black.opacity(0.35), radius: 2)
    }

    private var topButtons: some View {
        HStack(spacing: 22 * unit) {
            if platform.id == .shorts {
                Spacer(minLength: 0)
                Image(systemName: "magnifyingglass")
                Image(systemName: "camera")
                Image(systemName: "ellipsis").rotationEffect(.degrees(90))
            } else {
                Image(systemName: "camera")
            }
        }
        .font(font(23, .medium))
        .shadow(color: .black.opacity(0.35), radius: 2)
    }

    private var rightItems: [(symbol: String, label: String?)] {
        switch platform.id {
        case .tiktok:
            [("heart.fill", "12.4K"), ("ellipsis.bubble.fill", "318"), ("bookmark.fill", "1,027"),
             ("arrowshape.turn.up.right.fill", "214")]
        case .instagram:
            [("heart", "8,912"), ("bubble.right", "143"), ("paperplane", "96"), ("ellipsis", nil)]
        case .shorts:
            [("hand.thumbsup.fill", "5.1K"), ("hand.thumbsdown.fill", "Dislike"), ("text.bubble.fill", "87"),
             ("arrowshape.turn.up.right.fill", "Share"), ("arrow.2.squarepath", "Remix")]
        }
    }

    private var rightColumn: some View {
        VStack(spacing: 0) {
            if platform.id == .tiktok {
                avatar(46).overlay(alignment: .bottom) {
                    Image(systemName: "plus.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color(red: 0.99, green: 0.17, blue: 0.33))
                        .font(font(20))
                        .offset(y: 9 * unit)
                }
                Spacer(minLength: 0)
            }
            ForEach(Array(rightItems.enumerated()), id: \.offset) { _, item in
                VStack(spacing: 4 * unit) {
                    Image(systemName: item.symbol).font(font(platform.id == .instagram ? 26 : 28))
                    if let label = item.label {
                        Text(label).font(font(11, .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                    }
                }
                Spacer(minLength: 0)
            }
            if platform.id == .tiktok {
                Circle().fill(Color(white: 0.12)).frame(width: 44 * unit, height: 44 * unit)
                    .overlay(avatar(24))
            } else {
                RoundedRectangle(cornerRadius: 7 * unit).fill(Color(white: 0.2))
                    .frame(width: 32 * unit, height: 32 * unit)
                    .overlay(RoundedRectangle(cornerRadius: 7 * unit).strokeBorder(.white, lineWidth: 1.5 * unit))
                    .overlay(Image(systemName: "music.note").font(font(15)))
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 2)
    }

    private var bottomText: some View {
        VStack(alignment: .leading, spacing: 7 * unit) {
            Spacer(minLength: 0)
            HStack(spacing: 9 * unit) {
                if platform.id != .tiktok { avatar(32) }
                Text(platform.id == .shorts ? "@fridaybuilds" : "fridaybuilds").font(font(15, .semibold))
                if platform.id == .instagram {
                    pill("Follow", fill: .clear, text: .white)
                } else if platform.id == .shorts {
                    pill("Subscribe", fill: .white, text: .black)
                }
            }
            Text(title.isEmpty ? "New video" : title).font(font(14)).lineLimit(2)
            Text(hashtags).font(font(14, .semibold)).lineLimit(1)
            HStack(spacing: 6 * unit) {
                Image(systemName: "music.note")
                Text("original sound · fridaybuilds")
            }
            .font(font(12)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shadow(color: .black.opacity(0.5), radius: 2)
    }

    private var hashtags: String {
        let tags = title.split(separator: " ").filter { $0.hasPrefix("#") }
        return tags.isEmpty ? "#fridaybuilds #build" : tags.joined(separator: " ")
    }

    private func pill(_ label: String, fill: Color, text: Color) -> some View {
        Text(label).font(font(12, .semibold)).foregroundStyle(text)
            .padding(.horizontal, 11 * unit).padding(.vertical, 5 * unit)
            .background(fill, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.8), lineWidth: 1))
    }

    private func avatar(_ diameter: CGFloat) -> some View {
        Circle()
            .fill(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: diameter * unit, height: diameter * unit)
            .overlay(Text("F").font(font(diameter * 0.5, .bold)))
            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5 * unit))
    }

    private var navItems: [(symbol: String, label: String)] {
        switch platform.id {
        case .tiktok:
            [("house.fill", "Home"), ("person.2", "Friends"), ("plus.app.fill", ""), ("tray", "Inbox"),
             ("person", "Profile")]
        case .instagram:
            [("house", ""), ("play.rectangle.fill", ""), ("paperplane", ""), ("magnifyingglass", ""),
             ("person.crop.circle", "")]
        case .shorts:
            [("house", "Home"), ("play.square.stack.fill", "Shorts"), ("plus.circle", ""),
             ("rectangle.stack", "Subscriptions"), ("person.crop.circle", "You")]
        }
    }

    private var nav: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(navItems.enumerated()), id: \.offset) { _, item in
                    VStack(spacing: 3 * unit) {
                        Image(systemName: item.symbol).font(font(item.label.isEmpty ? 26 : 21))
                        if !item.label.isEmpty {
                            Text(item.label).font(font(9, .medium)).lineLimit(1).minimumScaleFactor(0.6)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 10 * unit)
            Spacer(minLength: 0)
            Capsule().frame(width: 134 * unit, height: 5 * unit).padding(.bottom, 8 * unit)
        }
        .background(.black)
    }
}
