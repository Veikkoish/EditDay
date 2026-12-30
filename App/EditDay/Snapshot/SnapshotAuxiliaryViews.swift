import EditDayCore
import EditDayPipeline
import EditDayServices
import SwiftUI

/// Sound effects in the Audio tab, with a file of the user's and long names.
struct SoundEffectsSnapshot: View {
    let model: ProjectModel

    var body: some View {
        let web = { (id: String, title: String, seconds: Double) in
            SoundResult(title: title, seconds: seconds, candidate: SoundCandidate(id: id, service: "lotsofsounds", title: title, seconds: seconds, license: "CC0 1.0"))
        }
        let results = [
            SoundResult(title: "my whoosh", seconds: 0.6, path: "/tmp/my whoosh.wav"), web("1", "Woosh Slide In", 0.57),
            web("2", "Cinematic Whoosh Hit With a Very Long Name That Does Not Fit", 0.5), web("3", "Dynamic Whoosh", 12.7),
        ]
        VStack(alignment: .leading, spacing: 8) {
            SegmentedBar(options: SoundTab.allCases, selection: .constant(.effects)) { $0.rawValue }
            SoundEffectPanel(model: model, browser: SoundBrowser(still: results, kind: .whoosh), still: true)
        }
        .padding(8)
    }
}

/// The Audio tab as a still: tab bar, sample catalog results with the artist filter, and the action row.
struct AudioSnapshot: View {
    let model: ProjectModel

    private static func sample(_ id: String, _ title: String, _ artist: String) -> CatalogTrack {
        let json = #"{"id":"\#(id)","title":"\#(title)","artist":"\#(artist)","genres":[],"duration":134,"url":"https://cdn.example.org/\#(id).mp3","license":"CC BY 4.0","credit":"","source":"x","fileExtension":"mp3"}"#
        return try! JSONDecoder().decode(CatalogTrack.self, from: Data(json.utf8))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack { SegmentedBar(options: BottomTab.allCases, selection: .constant(BottomTab.audio)) { $0.rawValue }; Spacer() }
                .padding(.horizontal, 12).padding(.vertical, 7)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                MusicBrowser(model: model, still: [
                    Self.sample("1", "Calm Day", "Ada Lovelace"), Self.sample("2", "Night Drive", "Ada Lovelace"),
                    Self.sample("3", "Slow Morning", "Bo Diddley"),
                ])
                .frame(maxHeight: .infinity)
                HStack(spacing: 6) {
                    ForEach(["Add Audio…", "Align Mic…", "Mixer…"], id: \.self) {
                        Text($0).font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
            .padding(8)
        }
    }
}
