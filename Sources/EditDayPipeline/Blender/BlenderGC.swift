import EditDayCore
import Foundation

/// Deletes rendered Blender clips nothing uses any more: not the project, not its last 20 versions, not a reversed copy
/// that could be turned forward again. Models and scripts in the project's `blender/` folder are never candidates.
public enum BlenderGC {
    public static func gc(projectDir: URL, dryRun: Bool, now: Date = Date()) throws(PipelineError) -> MotionGCResult {
        let all = MotionGC.files(projectDir: projectDir, folder: BlenderShots.folder)
        guard !all.isEmpty else { return MotionGCResult(removed: [], bytes: 0, dryRun: dryRun) }
        let texts = try MotionGC.referenceTexts(projectDir: projectDir) + reversedTexts(projectDir)
        let unused = all.filter { file in
            now.timeIntervalSince(file.modified) >= MotionGC.grace && !texts.contains { $0.contains(file.name.lowercased()) }
        }
        return MotionGC.remove(unused, folder: BlenderShots.folder, dryRun: dryRun)
    }

    private static func reversedTexts(_ projectDir: URL) throws(PipelineError) -> [String] {
        let folder = projectDir.appendingPathComponent(ReverseClip.folder, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        do {
            return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".reversed.json") }
                .map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8).lowercased().replacingOccurrences(of: "\\/", with: "/") }
        } catch { throw .user("cannot read \(ReverseClip.folder), nothing removed: \(error.localizedDescription)") }
    }
}
