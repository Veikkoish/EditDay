import EditDayCore
import EditDayPipeline
import SwiftUI

/// Text > Captions: captions from a subtitle file.
struct SubtitleImportMenu: View {
    let model: ProjectModel
    @State private var report: SubtitleImportSummary?

    var body: some View {
        Menu {
            Button("Import Subtitles…") { run(nil) }
            if !model.content.captions.isEmpty {
                let spoken = model.content.inputs.words?.spoken ?? .english
                Menu("Import as Translation") {
                    ForEach(SpeechLanguage.all.filter { $0 != spoken }, id: \.code) { language in
                        Button(language.name) { run(language) }
                    }
                }
            }
            if SubtitleImport.hasImported(model.content.inputs.project) {
                Divider()
                Button("Use Automatic Captions") { model.useAutomaticCaptions() }
            }
        } label: {
            Label("Subtitle File", systemImage: "doc.text")
        }
        .fixedSize()
        .help("Use an .srt or .vtt file as the captions")
        .accessibilityIdentifier("subtitle-file")
        .alert("Subtitles imported", isPresented: Binding { report != nil } set: { if !$0 { report = nil } }, presenting: report) { _ in
            Button("OK") {}
        } message: { summary in
            Text(summary.humanLines.joined(separator: "\n"))
        }
    }

    private func run(_ language: SpeechLanguage?) {
        Task {
            // Nothing to say when everything went in as it was.
            if let summary = await model.importSubtitles(as: language), !summary.notes.isEmpty { report = summary }
        }
    }
}
