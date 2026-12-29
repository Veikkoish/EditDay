#if DEBUG
    import EditDayInboxKit
    import Foundation

    /// For the simulator, in debug builds only. `--show connect|empty|media|problem|shutout|projects|settings` draws a screen with made-up content.
    @MainActor
    enum PhoneDebug {
        static func shows(_ screen: String) -> Bool { CommandLine.arguments.contains("--show") && CommandLine.arguments.contains(screen) }

        /// Whether the ordinary start is replaced.
        static func run(_ model: PhoneModel) -> Bool {
            let words = CommandLine.arguments
            guard let i = words.firstIndex(of: "--show"), words.count > i + 1 else { return false }
            show(words[i + 1], model)
            return true
        }

        private static func show(_ screen: String, _ model: PhoneModel) {
            func job(_ name: String, _ kind: InboxKind, _ size: Int, _ state: InboxJob.State, to project: String = "wireless-charging", at: Double = 0,
                     done: Double = 0, problem: InboxError? = nil, arrived: Bool = false) -> InboxJob {
                var job = InboxJob(id: name, name: name, kind: kind, size: size, added: Date(timeIntervalSince1970: at), state: state)
                job.project = InboxProject(id: project, title: project); job.done = done; job.problem = problem?.message; job.arrived = arrived
                return job
            }
            let projects = InboxProjects(projects: ["wireless-charging", "Mouse teardown", "Why the coil hums and what to do about it, part two"]
                .map { InboxProject(id: $0, title: $0) }, wanted: [InboxProject(id: "w", title: "Mug warmer")])
            let busy = [
                job("IMG_4601.HEIC", .photo, 3_200_000, .new), job("A video with quite a long name from the workbench.MOV", .video, 412_000_000, .new),
                job("IMG_4591.MOV", .video, 1_200_000_000, .sending, at: 5, done: 0.42), job("IMG_4588.HEIC", .photo, 2_100_000, .sent, at: 4),
                job("IMG_4570.MOV", .video, 900_000_000, .sent, to: "Mug warmer", at: 3),
                job("IMG_4400.MOV", .video, 900_000_000, .sent, to: "Mouse teardown", at: 2, arrived: true),
            ]
            let stuck = [
                job("IMG_4591.MOV", .video, 1_200_000_000, .sending, to: "Mug warmer", at: 2, done: 0.3, problem: .unreachable),
                job("IMG_4592.MOV", .video, 1_200_000_000, .sending, at: 1, problem: .unknownProject),
                job("IMG_4593.MOV", .video, 1_200_000_000, .sending, to: "Mouse teardown", done: 0.8, problem: .diskFull),
            ]
            let jobs = ["empty", "connect"].contains(screen) ? [] : ["problem", "shutout"].contains(screen) ? stuck : busy
            model.show(host: screen == "connect" ? nil : "box.tail1234.ts.net", jobs: jobs, projects: projects,
                       problem: ["problem": .unreachable, "connect": .wrongCode, "shutout": .notPaired][screen],
                       notice: screen == "problem" ? "2 files were not copied before EditDay was closed. Pick what is missing below again." : nil,
                       copying: screen == "media" ? 3 : 0, status: InboxStatus(free: 812_000_000_000, backup: Date().timeIntervalSince1970 - 40000))
        }
    }
#endif
