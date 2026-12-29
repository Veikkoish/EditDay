import EditDayInboxKit
import Foundation
import Testing

@Suite struct InboxGroupTests {
    private func job(_ id: String, _ project: String?, _ state: InboxJob.State, size: Int = 100, done: Double = 0, at: Double = 0,
                     problem: String? = nil, arrived: Bool? = nil) -> InboxJob {
        var job = InboxJob(id: id, name: id, kind: .video, size: size, added: Date(timeIntervalSince1970: at), state: state)
        job.project = project.map { InboxProject(id: $0, title: $0.uppercased()) }
        job.done = done; job.problem = problem; job.arrived = arrived
        return job
    }

    @Test func groupsByProjectWithTheNewestFirst() {
        let groups = InboxGroup.groups([job("1", "a", .sent, at: 1), job("2", "b", .sending, at: 2), job("3", nil, .new, at: 3), job("4", "b", .sent, at: 4)])
        #expect(groups.map(\.id) == ["B", "A"])
        #expect(groups[0].sent == 1)
        // Wished for on the phone, made by the Mac, sent to once more: still one project.
        var again = job("5", "a", .sending, at: 5)
        again.project = InboxProject(id: "id-on-the-mac", title: "A")
        #expect(InboxGroup.groups([job("1", "a", .sent, at: 1), again]).map(\.jobs.count) == [2])
    }

    @Test func progressGoesByBytes() {
        let group = InboxGroup(project: .init(id: "a", title: "A"), jobs: [job("photo", "a", .sent, size: 100), job("video", "a", .sending, size: 900, done: 0.5)])
        #expect(abs(group.done - 0.55) < 0.0001)
    }

    @Test func statesInOrderOfWhatTheOwnerMustKnow() {
        func state(_ jobs: InboxJob...) -> InboxGroup.State { InboxGroup(project: .init(id: "a", title: "A"), jobs: jobs).state }
        let away = InboxError.unreachable.message, full = InboxError.diskFull.message
        #expect(state(job("1", "a", .sending)) == .sending)
        #expect(state(job("1", "a", .sending, problem: away)) == .waiting)
        #expect(state(job("1", "a", .sending, problem: away), job("2", "a", .sending)) == .sending)
        #expect(state(job("1", "a", .sending), job("2", "a", .sending, problem: full)) == .stuck(full))
        #expect(state(job("1", "a", .sent), job("2", "a", .sent, arrived: true)) == .onServer)
        #expect(state(job("1", "a", .sent, arrived: true)) == .onMac)
    }

    @Test func tellsOnlyWhatChangedAndMatters() {
        let away = InboxError.unreachable.message, full = InboxError.diskFull.message
        let going = [job("1", "a", .sent), job("2", "a", .sending)]
        #expect(InboxNews.between(going, [job("1", "a", .sent), job("2", "a", .sent)]).map(\.body) == ["2 files are on your server. You can put the phone away."])
        #expect(InboxNews.between(going, [job("1", "a", .sent), job("2", "a", .sending, problem: full)]).map(\.body) == [full])
        // A lift or a server that restarts is not worth a buzz, and nothing is said twice.
        #expect(InboxNews.between(going, [job("1", "a", .sent), job("2", "a", .sending, problem: away)]).isEmpty)
        let done = [job("1", "a", .sent)]
        #expect(InboxNews.between(done, done).isEmpty)
        #expect(InboxNews.between([], done).isEmpty)
    }
}
