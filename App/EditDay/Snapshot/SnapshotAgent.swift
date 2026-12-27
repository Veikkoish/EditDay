import EditDayCore
import EditDayPipeline
import SwiftUI

extension SnapshotKind {
    /// Never talks to Claude Code: the conversation is made up here.
    @MainActor
    func agent(_ model: ProjectModel, paths: EditDayPaths, time: Double?, select: String?) async throws -> AnyView {
        let options = select?.split(separator: ",").map(String.init) ?? []
        var earlier = ChatLog()
        earlier.say("Cut the pauses between the sentences and the retakes")
        let sample = Self.sampleChat(version: model.version, working: options.contains("working"))
        model.agents.show(options.contains("empty") ? [ChatLog()] : [earlier, sample], working: !options.contains("empty"))
        model.timeline.selected = model.content.inputs.project.cutaways.first.map { .graphic($0.id) }
        if self == .windowAgent {
            model.panels.show(.agent)
            return try await window(model, paths: paths, size: (1512, 945), libraryOpen: false, tall: false, time: time)
        }
        return AnyView(AgentPanel(project: model, agents: model.agents, still: !CommandLine.arguments.contains("--native"))
            .frame(width: options.lazy.compactMap(Double.init).first ?? 320, height: 720).background(Surface.panel))
    }

    private static func sampleChat(version: Int, working: Bool) -> ChatLog {
        var log = ChatLog()
        log.model = "opus"
        log.say("Make this one smaller and move it a bit later")
        for event: AgentEvent in [.said("I’ll look at what is selected first."),
                                  .using(id: "a", tool: "Bash", input: ["command": "eday timeline --json", "description": "Reads the timeline"]),
                                  .used(id: "a", output: "", failed: false),
                                  .using(id: "b", tool: "Bash", input: ["command": "eday set c1 scale=0.6 start=+0.5", "description": "Makes the picture smaller"]),
                                  .used(id: "b", output: "", failed: false)] { log.apply(event) }
        log.add([.init(version: version - 1, summary: "Set scale to 60 %"), .init(version: version, summary: "Moved coil diagram 0.5 s later")], to: "b")
        log.apply(.said("Done. It is **60 %** of its old size and comes half a second later, when you say “coil”."))
        log.apply(.spent(AgentUsage(seconds: 14, input: 900, output: 610, cacheRead: 41_000, cacheWrite: 5_200, dollars: 0.0713)))
        log.say("Put it on YouTube")
        log.apply(.using(id: "c", tool: "Bash", input: ["command": "eday publish youtube upload --visibility private", "description": "Uploads the video to YouTube"]))
        if !working {
            _ = log.ask(tool: "Bash", input: ["command": "eday publish youtube upload --visibility private", "description": "Uploads the video to YouTube"],
                        why: "It wants to run a command that EditDay does not allow by itself.")
        }
        return log
    }
}
