import ArgumentParser
import EditDayCore
import EditDayPipeline
import Foundation

struct ReframeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reframe", abstract: "Keep the speaker's face in the frame, for footage of another shape than the video.",
        discussion: """
            eday reframe V1:c3                 this clip goes with the face
            eday reframe --all                 every clip on V1 whose picture has another shape (one undo step)
            eday reframe --all --off           the middle of the picture again
            The framing stands still while the face stays near its place, and glides when it does not. Faces are found on this Mac,
            once per file. With several people it is the one seen largest and longest.
            """)
    @OptionGroup var options: EditOptions
    @Argument(help: "Clips on V1, e.g. V1:c3.") var clips: [String] = []
    @Flag(help: "Every clip on V1.") var all = false
    @Flag(help: "Show the middle of the picture again.") var off = false

    func validate() throws {
        guard clips.isEmpty == all else { throw ValidationError("name the clips (V1:c3) or give --all") }
    }

    func run() async throws {
        let say = LiveLine.say
        try await AgentCommand.run(options) { edits throws(PipelineError) in
            defer { say("") }
            return try await edits.reframe(clips, !off) { done in say("Finding faces \(Int(done * 100)) %") }
        }
    }
}

/// One line on the terminal that is written over; nothing when nobody watches.
enum LiveLine {
    static let say = { @Sendable (text: String) in
        if isatty(STDERR_FILENO) == 1 { FileHandle.standardError.write(Data("\r\u{1B}[K\(text)".utf8)) }
    }
}
