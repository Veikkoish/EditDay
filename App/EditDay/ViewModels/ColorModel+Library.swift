import AppKit
import EditDayCore
import EditDayPipeline
import UniformTypeIdentifiers

/// Importing LUTs, and the library of looks.
extension ColorModel {
    /// The LUT of the clip shown has a table to draw.
    var lutShows: Bool {
        guard let lut = draft.lut else { return true }
        return project?.content.timeline.luts[lut.file] != nil || broughtLUTs[lut.file] != nil
    }

    func chooseLUT() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube")].compactMap { $0 }
        panel.prompt = "Import"
        panel.message = "Choose a .cube LUT. It is copied into the project."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importLUT(url)
    }

    /// Puts it on what is graded, at the strength of the one it replaces.
    func importLUT(_ url: URL) {
        guard let project, canGrade else { return }
        let amount = draft.lut?.amount ?? 1, folder = project.directory, graded = subject
        Task {
            // A large one takes a moment to read.
            let result = await Task.detached(priority: .userInitiated) { () -> Result<(applied: AppliedLUT, table: ColorLUT), PipelineError> in
                do throws(PipelineError) { return .success(try LUTFiles.bring(url, into: folder, amount: amount < 0.01 ? 1 : amount)) } catch { return .failure(error) }
            }.value
            switch result {
            case .failure(let error): project.errorMessage = error.message
            case .success(let lut):
                // Another clip was chosen while it was read.
                guard graded == subject else { return }
                broughtLUTs[lut.applied.file] = lut.table
                change { $0.lut = lut.applied }
            }
        }
    }

    /// `look` with its LUTs copied into the project, or nil after saying why not.
    func bring(_ look: ColorLook, amount: Double = 1) -> AppliedLook? {
        guard let project else { return nil }
        do throws(PipelineError) {
            let applied = try library.applied(look, amount: amount, to: project.directory)
            broughtLUTs.merge(library.luts(of: [look])) { _, new in new }
            return applied
        } catch {
            project.errorMessage = error.message
            return nil
        }
    }

    // MARK: - Library

    /// The look of the user's that saving under this name would replace.
    func savedLook(named name: String) -> ColorLook? { library.saved(named: name) }

    func saveLook(named name: String) {
        do throws(PipelineError) {
            let look = try library.save(name: name, grade: draft, from: project?.directory, replacing: true)
            drawLooks(again: true)
            notice = "Saved \(look.name) to Looks"
        } catch { project?.errorMessage = error.message }
    }

    func removeLook(_ look: ColorLook) {
        do throws(PipelineError) { try library.remove(look); drawLooks(again: true) } catch { project?.errorMessage = error.message }
    }

    func isSaved(_ look: ColorLook) -> Bool { !ColorLook.builtIn.contains(look) }
}
