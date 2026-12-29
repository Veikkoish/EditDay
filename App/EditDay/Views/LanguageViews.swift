import EditDayCore
import EditDayPipeline
import SwiftUI

/// Choosing a spoken language: what the installed Whisper model knows, English first.
struct LanguagePicker: View {
    let title: String
    let selection: SpeechLanguage
    var paths = EditDayPaths()
    let onChange: (SpeechLanguage) -> Void
    @State private var choices: [SpeechLanguage] = []

    var body: some View {
        Picker(title, selection: Binding(get: { selection }, set: { if $0 != selection { onChange($0) } })) {
            Text(SpeechLanguage.english.name).tag(SpeechLanguage.english)
            if choices.count > 1 { Text("Detect the Language").tag(SpeechLanguage.auto) }
            // A choice made elsewhere stays visible, whatever the model here knows.
            if !selection.isEnglish, choices.count <= 1 || !(choices + [.auto]).contains(selection) {
                Text(selection.isAuto ? "Detect the Language" : selection.name).tag(selection)
            }
            if choices.count > 1 {
                Divider()
                ForEach(choices.filter { !$0.isEnglish }, id: \.code) { Text($0.name).tag($0) }
            }
        }
        .onAppear { choices = SpeechLanguages.whisperLanguages(paths: paths) }
        .uiTestID("language-picker")
    }
}

/// The language of this project, beside the button that transcribes.
struct ProjectLanguagePicker: View {
    let model: ProjectModel

    var body: some View {
        LanguagePicker(title: "Spoken language", selection: SpeechLanguage(stored: model.content.inputs.project.language), paths: model.paths) { model.setLanguage($0) }
            .fixedSize()
            .help("The language that is transcribed. Transcribe again after changing it.")
            .disabled(model.workflowProgress != nil)
    }
}

/// What to do when the transcript is in another language, or the model cannot hear the one chosen. Nothing otherwise.
struct ProjectLanguageNote: View {
    let model: ProjectModel

    private var chosen: SpeechLanguage { SpeechLanguage(stored: model.content.inputs.project.language) }

    var body: some View {
        if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }

    private var note: String? {
        if let problem = SpeechLanguages.whisperProblem(chosen, paths: model.paths) { return problem }
        guard let heard = model.content.inputs.words?.spoken else { return nil }
        if chosen.isAuto { return "Heard as \(heard.name)." }
        return heard.base == chosen.base ? nil : "This transcript was heard as \(heard.name). Transcribe again to hear it in \(chosen.name)."
    }
}

/// Text > Captions: the captions as spoken, or a translation of them.
struct CaptionLanguageMenu: View {
    let model: ProjectModel

    var body: some View {
        let shown = model.content.shownTranslation, made = model.content.translationLanguages
        let spoken = model.content.inputs.words?.spoken ?? .english
        VStack(alignment: .leading, spacing: 4) {
            Menu {
                item("As Spoken (\(spoken.name))", on: shown == nil) { model.showCaptions(in: nil) }
                ForEach(made, id: \.code) { language in
                    item(language.name, on: shown == language) { model.showCaptions(in: language) }
                }
                Divider()
                Menu("Add Translation") {
                    ForEach(SpeechLanguage.all.filter { $0 != spoken && !made.contains($0) }, id: \.code) { language in
                        Button(language.name) { model.addTranslation(language) }
                    }
                }
                if let shown { Button("Delete \(shown.name) Translation", role: .destructive) { model.removeTranslation(shown) } }
            } label: {
                Label(shown?.name ?? "As Spoken (\(spoken.name))", systemImage: "globe")
            }
            .fixedSize()
            .help("Language of the captions in the video and in subtitles")
            .accessibilityLabel("Caption language")
            .accessibilityIdentifier("caption-language")
            if let shown, let hint = hint(shown) {
                Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func hint(_ language: SpeechLanguage) -> String? {
        let missing = model.content.translation(language).count { $0.text == nil }
        guard missing > 0 else { return nil }
        return "\(counted(missing, "caption")) without a translation. Double-click to write one, or ask Claude to translate the captions to \(language.name)."
    }

    private func item(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { on }, set: { _ in if !on { action() } }))
    }
}

/// Settings > Speech.
struct SpeechSettings: View {
    let paths: EditDayPaths
    var report: SpeechLanguagesReport?
    @State private var loaded: SpeechLanguagesReport?
    @State private var downloading: SpeechLanguage?
    @State private var error: String?

    private var shown: SpeechLanguagesReport? { loaded ?? report }

    var body: some View {
        Section("Speech") {
            LanguagePicker(title: "Language of new projects", selection: SpeechLanguage(stored: shown?.defaultLanguage), paths: paths, onChange: setDefault)
            if let shown {
                Text(whisper(shown)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                LabeledContent("Apple speech (only for eday)") {
                    Text(names(shown.appleInstalled)).multilineTextAlignment(.trailing)
                }
                if !shown.appleDownloadable.isEmpty {
                    HStack {
                        Menu("Download for Apple Speech") {
                            ForEach(shown.appleDownloadable.compactMap { SpeechLanguage($0) }, id: \.code) { language in Button(language.name) { download(language) } }
                        }
                        .fixedSize().disabled(downloading != nil)
                        if let downloading { ProgressView().controlSize(.small); Text("Downloading \(downloading.name)…").font(.caption) }
                    }
                    Text("Free, from Apple. Whisper needs no download for these.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
        .task { await refresh() }
    }

    private func whisper(_ report: SpeechLanguagesReport) -> String {
        switch report.whisper.count {
        case 0: "The Whisper model is not installed."
        case 1: "\(report.whisperModel ?? "The Whisper model") is an English-only model. Other languages need the multilingual one."
        default: "Whisper hears \(report.whisper.count) languages, on this Mac."
        }
    }

    private func names(_ codes: [String]) -> String {
        codes.isEmpty ? "None installed" : codes.compactMap { SpeechLanguage($0)?.name }.joined(separator: ", ")
    }

    private func refresh() async { loaded = await SpeechLanguages.report(paths: paths) }

    private func setDefault(_ language: SpeechLanguage) {
        do throws(PipelineError) { try SpeechLanguages.setDefault(language, paths: paths); error = nil } catch { self.error = error.message }
        Task { await refresh() }
    }

    private func download(_ language: SpeechLanguage) {
        downloading = language
        error = nil
        Task {
            do throws(PipelineError) { try await SpeechLanguages.downloadApple(language) } catch { self.error = error.message }
            await refresh()
            downloading = nil
        }
    }
}
