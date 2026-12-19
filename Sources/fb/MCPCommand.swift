import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "mcp", abstract: "Serve local project tools over MCP stdio (no publishing or paid APIs).")
    @Option(name: .long, help: "Project directory (defaults to the active project).") var project: String?

    func run() async throws {
        let paths = EditDayPaths()
        let dir = try await guarded { () throws(PipelineError) in try ProjectResolver.resolve(explicit: project, paths: paths) }
        let server = LocalMCPServer(projectDir: dir, paths: paths)
        while let line = readLine(strippingNewline: true) {
            if let response = await server.response(to: line) {
                FileHandle.standardOutput.write(Data((response + "\n").utf8))
            }
        }
    }
}
