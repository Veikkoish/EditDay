import Foundation
import Testing
@testable import EditDayCore

@Suite struct AgentPolicyTests {
    private let policy = AgentPolicy(project: URL(fileURLWithPath: "/Users/me/Movies/My Video"), eday: "/Applications/EditDay.app/Contents/MacOS/eday",
                                     readable: [URL(fileURLWithPath: "/Applications/EditDay.app/Contents/Resources/skills")])

    private func run(_ command: String, _ policy: AgentPolicy? = nil) -> AgentPolicy.Decision {
        (policy ?? self.policy).decide(tool: "Bash", input: ["command": .string(command)])
    }

    @Test(arguments: [
        "eday status", "  eday timeline --json ", "eday text \"It's here; $5 is 'fine'\" --at 3".replacingOccurrences(of: "$", with: "€"),
        "eday set c3 name='Coil; circles & more' x=0.4", "eday marks c2 --add '{\"shape\":\"box\",\"color\":\"#FF0000\"}'", "eday undo",
        "eday history --revert 12", "eday render --preview", "eday render --out renders/a.mp4", "eday transcribe", "eday transcribe --engine apple", "eday transcribe --language fi", "eday languages",
        "eday assets search \"usb cable\"", "eday assets search x --source wikipedia", "eday motion add --template counter --start-word 3 --end-word 9",
        "eday blender still 'mouse v3.blend'", "/Applications/EditDay.app/Contents/MacOS/eday status", "eday",
        "eday cutaway add --asset '/Users/me/Movies/My Video/assets/inbox/a.png' --at 2", "eday status --project '/Users/me/Movies/My Video/'",
        "eday publish --help", "eday subtitles --out renders/a.srt", "eday subtitles --out renders/a.fi.vtt", "eday grade save-look Warm", "eday stabilize V1:c1 --hold",
        "eday transition set --all --kind dissolve", "eday reframe --all", "eday fit --all --blur", "eday split c3 top --share 0.4", "eday punch alternate --all",
        "eday todo add \"It can't export to ../x; add a 'folder' setting\"", "eday todo add '~/Movies as the default folder'", "eday todo list",
        "eday captions translate fi '0=Hei siellä!' '1='", "eday captions translate fr \"0=l'avion\"",
        "eday style apply", "eday style apply 'My style' --without color", "eday style save Mine", "eday style list",
        "eday captions show original", "eday subtitles --language fi --vtt",
        "eday grade lut assets/film.cube video --amount 0.5",
        "eday cover set 3.2", "eday cover export --out renders/cover.png",
        "eday audio enhance --amount 60",
    ])
    func plainEditDayCommandsRun(_ command: String) { #expect(run(command) == .allow) }

    @Test(arguments: [
        "eday status; rm -rf ~", "eday status && ls", "eday status | sh", "eday status & ls", "eday text \"$(cat x)\" --at 1", "eday text `id` --at 1",
        "eday text \"`id`\" --at 1", "eday status > project.json", "eday status < x", "eday status\nrm x", "EDITDAY_HOME=/x eday status", "eday set c1 x=$HOME",
        "eday set c1 name=*", "eday status # x", "(eday status)", "eday text 'unclosed", "eday text \"a\\$b\" --at 1", "eday text {a,b} --at 1", "eday status \\\n rm",
        "rm -rf derived", "ls", "/tmp/eday status", "./eday status", "eday2 status", "sudo eday status", "eday text =ls --at 1", "eday text ^a --at 1", "",
        // Paid, public, gone for good, elsewhere.
        "eday transcribe --engine openai", "eday languages --download de", "eday languages --download=de",
        "eday transcribe --engine=openai", "eday transcribe --engine", "eday assets search x --source brave",
        "eday assets search x --source=brave", "eday publish youtube upload", "eday publish youtube connect", "eday motion gc", "eday blender gc",
        "eday motion --json gc", "eday blender make coil --script a.py", "eday open other", "eday new thing", "eday nonsense",
        "eday todo", "eday todo clear", "eday todo add $(id)", "eday --project x status",
        "eday status --project /Users/me/Movies/Other", "eday status --project=../Other", "eday render --out /tmp/x.mp4", "eday render --out=~/x.mp4".replacingOccurrences(of: "~", with: "'~'"),
        "eday render --out renders", "eday render --out=media/x.mov", "eday subtitles --out project.json", "eday subtitles --out renders/../script.md",
        "eday blender add m.blend --shot custom --script assets/a.py", "eday grade save-look Warm --replace", "eday grade --replace save-look Warm",
        "eday cover export --out /tmp/a.jpg", "eday cover export --out renders/a.mp4", "eday render --out renders/a.png",
        "eday grade lut /outside/film.cube", "eday grade lut ~/film.cube video",
        "eday style delete Mine", "eday style default Mine", "eday style save Mine --replace", "eday style",
        "eday assets search --source brave -- --help", "eday ingest -- /outside/a.mov -h",
        "eday set c1 image=/etc/passwd", "eday motion add --values-file ../x.json", "eday audio mix --set @/tmp/a.json", "eday ingest /Volumes/Card/a.mov",
    ])
    func everythingElseAsks(_ command: String) {
        guard case .ask(let why) = run(command) else { Issue.record("\(command): \(run(command))"); return }
        #expect(!why.isEmpty)
    }

    @Test func thePaidEngineAsksEvenWhenItIsTheDefault() {
        let paid = AgentPolicy(project: policy.project, speechEngine: "openai")
        #expect(run("eday transcribe", paid) == .ask("This speech engine costs money."))
        #expect(run("eday transcribe --timeline --engine whisper", paid) == .allow)
    }

    @Test func filesAreReadInTheProjectOnlyAndNeverChangedBehindEditDaysBack() {
        func decide(_ tool: String, _ path: String) -> AgentPolicy.Decision { policy.decide(tool: tool, input: ["file_path": .string(path)]) }
        #expect(decide("Read", "/Users/me/Movies/My Video/derived/agent-frame.png") == .allow && decide("Read", "script.md") == .allow)
        #expect(decide("Read", "/Applications/EditDay.app/Contents/Resources/skills/editday-color/SKILL.md") == .allow)
        #expect(policy.decide(tool: "Grep", input: ["pattern": "x"]) == .allow)
        for path in ["/Users/me/Movies/My Video 2/a", "../Other/project.json", "/etc/hosts"] {
            #expect(decide("Read", path) == .ask("It wants to read outside this project."), "\(path)")
        }
        for path in ["/Users/me/.editday/secrets/x.json", "/Users/me/Developer/editday/.env", ".env.local", "/Users/me/.ssh/id"] {
            guard case .deny = decide("Read", path) else { Issue.record("\(path)"); continue }
        }
        for path in ["project.json", "derived/words.json", ".history/0001-x.json", "agent-chat.json", "agent-chats/x.json", "assets/../project.json", "Derived/a", "/Users/me/.editday/secrets/a"] {
            guard case .deny = decide("Write", path) else { Issue.record("\(path)"); continue }
        }
        #expect(decide("Write", "assets/motion/a.html") == .ask("It wants to change a file."))
        for tool in ["WebFetch", "WebSearch", "Task", "mcp__x__y"] {
            guard case .ask = policy.decide(tool: tool, input: .null) else { Issue.record("\(tool)"); continue }
        }
        guard case .deny = policy.decide(tool: "Bash", input: ["command": "eday render", "run_in_background": true]) else { Issue.record("background"); return }
        guard case .ask = policy.decide(tool: "Bash", input: .null) else { Issue.record("no command"); return }
    }
}
