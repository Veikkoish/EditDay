#if DEBUG
    import EditDayInboxKit
    import Foundation

    /// For the simulator, in debug builds only. `--show connect|empty|media|problem|projects` draws a screen with made-up content;
    /// `--try <address> <code> <file> <project id>` sends one file for real, the way the buttons do.
    @MainActor
    enum PhoneDebug {
        static var showsProjects: Bool { CommandLine.arguments.contains("projects") && CommandLine.arguments.contains("--show") }

        /// Whether the ordinary start is replaced.
        static func run(_ model: PhoneModel) -> Bool {
            let words = CommandLine.arguments
            if let i = words.firstIndex(of: "--show"), words.count > i + 1 { show(words[i + 1], model); return true }
            if let i = words.firstIndex(of: "--try"), words.count > i + 4 {
                model.start()
                Task { await attempt(Array(words[(i + 1)...(i + 4)]), model) }
                return true
            }
            return false
        }

        private static func attempt(_ words: [String], _ model: PhoneModel) async {
            model.connect(address: words[0], code: words[1])
            for _ in 0..<100 where model.projects.projects.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            guard let project = model.projects.projects.first(where: { $0.id == words[3] }) else { return print("no project: \(model.problem ?? "")") }
            model.addFile(URL(fileURLWithPath: words[2]))
            model.send(to: project, wanted: false)
        }

        private static func show(_ screen: String, _ model: PhoneModel) {
            func job(_ name: String, _ kind: InboxKind, _ size: Int, _ state: InboxJob.State, done: Double = 0, problem: String? = nil) -> InboxJob {
                var job = InboxJob(id: name, name: name, kind: kind, size: size, added: Date(), state: state)
                job.project = InboxProject(id: "p", title: "wireless-charging"); job.done = done; job.problem = problem
                return job
            }
            let projects = InboxProjects(projects: ["wireless-charging", "Mouse teardown", "Why the coil hums and what to do about it, part two"]
                .map { InboxProject(id: $0, title: $0) }, wanted: [InboxProject(id: "w", title: "Mug warmer")])
            let jobs = screen == "media" || screen == "projects" ? [
                job("IMG_4601.HEIC", .photo, 3_200_000, .new), job("A video with quite a long name from the workbench.MOV", .video, 412_000_000, .new),
                job("IMG_4591.MOV", .video, 1_200_000_000, .sending, done: 0.42), job("IMG_4588.HEIC", .photo, 2_100_000, .sent),
            ] : screen == "problem" ? [job("IMG_4591.MOV", .video, 1_200_000_000, .sending, problem: InboxError.unknownProject.message)] : []
            model.show(host: screen == "connect" ? nil : "box.tail1234.ts.net", jobs: jobs, projects: projects,
                       problem: screen == "problem" ? InboxError.unreachable.message : screen == "connect" ? InboxError.wrongCode.message : nil)
        }
    }
#endif
