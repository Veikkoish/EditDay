import EditDayCore
import EditDayPipeline
import EditDayServices
import SwiftUI

extension InspectorView {
    /// Inspector chrome around a non-scrolling body, for snapshots.
    static func snapshot<Body: View>(tab: InspectorTab, @ViewBuilder body: () -> Body) -> some View {
        VStack(spacing: 0) {
            SegmentedBar(options: InspectorTab.allCases, selection: .constant(tab), label: { $0.rawValue }, horizontalPadding: 8)
                .padding(.vertical, 8)
            Divider()
            body()
        }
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
