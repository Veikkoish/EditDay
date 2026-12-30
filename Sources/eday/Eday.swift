import ArgumentParser
import EditDayCore
import Foundation

@main
struct Eday: AsyncParsableCommand {
    static func main() async {
        RunningTools.stopOnInterrupt()
        await main(nil)
    }

    static let configuration = CommandConfiguration(
        commandName: "eday",
        abstract: "EditDay command-line tool.",
        subcommands: [NewCommand.self, IngestCommand.self, StatusCommand.self, OpenCommand.self, DoctorCommand.self,
            TranscribeCommand.self, LanguagesCommand.self, ScriptCommand.self, CaptionsCommand.self, TranscriptCommand.self, EvalCommand.self,
            UsageCommand.self, RoughcutCommand.self, StyleCommand.self, CutListCommand.self, RenderCommand.self, SheetCommand.self, HistoryCommand.self,
            GradeCommand.self,
            CutawayCommand.self, CutawaysCommand.self, AssetsCommand.self, BrollCommand.self, MotionCommand.self,
            LayoutCommand.self, BackgroundCommand.self, PublishCommand.self, SuggestCommand.self, CheckCommand.self, SubtitlesCommand.self,
            HereCommand.self, TimelineCommand.self, SetCommand.self, TextCommand.self, WordsCommand.self, UndoCommand.self,
            FrameCommand.self, CameraCommand.self, MarksCommand.self, LookCommand.self, MaskCommand.self, StabilizeCommand.self, TransitionCommand.self, FormatCommand.self, ReframeCommand.self, FitCommand.self, SplitCommand.self, PunchCommand.self, FreezeCommand.self, CoverCommand.self, RampCommand.self, KeyframesCommand.self, AudioCommand.self, SfxCommand.self, BlenderCommand.self,
            InboxCommand.self, TodoCommand.self,
        ]
    )
}
