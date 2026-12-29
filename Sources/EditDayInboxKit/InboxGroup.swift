import Foundation

/// What was sent to one project, as the phone shows it.
public struct InboxGroup: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
        /// Only the owner can help: another project, a full disk, a new pairing.
        case stuck(String)
        /// Goes on by itself when the server is there again.
        case waiting
        case sending
        case onServer
        case onMac
    }

    public var project: InboxProject
    public var jobs: [InboxJob]
    /// By name: a project that the Mac made for the phone has another id there than the wish had here.
    public var id: String { project.title }

    public init(project: InboxProject, jobs: [InboxJob]) { self.project = project; self.jobs = jobs }

    /// The newest project first; what still waits for one is not in here.
    public static func groups(_ jobs: [InboxJob]) -> [InboxGroup] {
        var groups: [InboxGroup] = []
        for job in jobs where job.state != .new {
            guard let project = job.project else { continue }
            if let i = groups.firstIndex(where: { $0.id == project.title }) { groups[i].jobs.append(job) } else {
                groups.append(InboxGroup(project: project, jobs: [job]))
            }
        }
        return groups.sorted { ($0.jobs.last?.added ?? .distantPast) > ($1.jobs.last?.added ?? .distantPast) }
    }

    public var state: State {
        let open = jobs.filter { $0.state == .sending }
        if open.isEmpty { return jobs.allSatisfy { $0.arrived == true } ? .onMac : .onServer }
        if let stuck = open.compactMap(\.problem).first(where: { $0 != InboxError.unreachable.message }) { return .stuck(stuck) }
        return open.contains { $0.problem == nil } ? .sending : .waiting
    }

    /// 0…1 by bytes, since a photo and a long video are not the same amount of work.
    public var done: Double {
        let all = jobs.reduce(0) { $0 + Double($1.size) }
        guard all > 0 else { return 0 }
        return jobs.reduce(0) { $0 + Double($1.size) * ($1.state == .sent ? 1 : $1.done) } / all
    }

    public var sent: Int { jobs.count { $0.state == .sent } }
}

/// Worth a notification while the phone is in the pocket.
public struct InboxNews: Sendable, Equatable {
    /// The newer one replaces the older one about the same project.
    public var id: String
    public var title: String
    public var body: String

    public static func between(_ before: [InboxJob], _ after: [InboxJob]) -> [InboxNews] {
        let old = Dictionary(InboxGroup.groups(before).map { ($0.id, $0.state) }) { first, _ in first }
        return InboxGroup.groups(after).compactMap { group in
            guard let was = old[group.id], was != group.state else { return nil }
            switch group.state {
            case .onServer:
                guard was != .onMac else { return nil }
                let files = group.jobs.count == 1 ? "1 file is" : "\(group.jobs.count) files are"
                return InboxNews(id: group.id, title: group.project.title, body: "\(files) on your server. You can put the phone away.")
            case .stuck(let why): return InboxNews(id: group.id, title: "\(group.project.title) needs you", body: why)
            case .waiting, .sending, .onMac: return nil
            }
        }
    }
}
