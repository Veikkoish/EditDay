import Foundation

/// Where faces were seen in one video file, measured a few times a second. Kept in `derived/`, never in the project.
public struct FaceTrack: Codable, Sendable, Equatable {
    public struct Sample: Codable, Sendable, Equatable {
        /// Seconds in the file.
        public var time: Double
        /// In fractions of the upright picture, top-left origin.
        public var faces: [NormalizedRect]

        public init(time: Double, faces: [NormalizedRect]) { self.time = time; self.faces = faces }

        /// One short line per moment: the time, then x y width height of each face.
        public init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer(), n = try c.decode(String.self).split(separator: " ").compactMap { Double($0) }
            guard n.count % 4 == 1 else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "a time, then 4 numbers per face") }
            self.init(time: n[0], faces: stride(from: 1, to: n.count, by: 4).map { NormalizedRect(x: n[$0], y: n[$0 + 1], width: n[$0 + 2], height: n[$0 + 3]) })
        }

        public func encode(to encoder: any Encoder) throws {
            let numbers = [time] + faces.flatMap { [$0.x, $0.y, $0.width, $0.height] }
            var c = encoder.singleValueContainer()
            try c.encode(numbers.map { "\(($0 * 1e4).rounded() / 1e4)" }.joined(separator: " "))
        }
    }

    /// The upright picture in its own pixels.
    public var width: Double
    public var height: Double
    public var samples: [Sample]

    public init(width: Double, height: Double, samples: [Sample]) { self.width = width; self.height = height; self.samples = samples }

    public var isValid: Bool {
        width.isFinite && height.isFinite && width > 0 && height > 0 && zip(samples, samples.dropFirst()).allSatisfy { $0.time < $1.time }
            && samples.allSatisfy { $0.time.isFinite && $0.faces.allSatisfy { $0.width > 0 && $0.height > 0 && $0.x.isFinite && $0.y.isFinite && $0.width.isFinite && $0.height.isFinite } }
    }

    // MARK: - Who to follow

    /// Someone who left is still the same person when they are back near there this soon.
    static let memory = 60.0
    /// Somebody else is followed only while the first one is away for longer than this.
    static let absence = 2.0
    /// Picture widths a second someone may walk and still be the same person from one look to the next, however small the face.
    static let pace = 0.6

    /// One face per moment, in order: the speaker. That is whoever is seen the largest and the longest, added up over the file, so
    /// neither a passer-by close to the camera nor a small face in the background wins. While they are away, the next one.
    /// Moments without a face are left out.
    public var speaker: [(time: Double, face: NormalizedRect)] {
        struct Person { var seen: [(time: Double, face: NormalizedRect)], weight: Double }
        var people: [Person] = [], near: [Int] = []
        for sample in samples where !sample.faces.isEmpty {
            near.removeAll { sample.time - (people[$0].seen.last?.time ?? 0) > Self.memory }
            var pairs: [(person: Int, face: Int, distance: Double)] = []
            for person in near {
                guard let (time, last) = people[person].seen.last else { continue }
                let away = sample.time - time, walked = away <= 0.5 ? Self.pace * away : 0
                for (i, face) in sample.faces.enumerated() {
                    // In picture widths, so that sideways and up count the same.
                    let distance = hypot(face.midX - last.midX, (face.midY - last.midY) * height / width)
                    let alike = face.width / last.width
                    if distance < max(0.8 * max(face.width, last.width), walked), alike > 0.4, alike < 2.5 { pairs.append((person, i, distance)) }
                }
            }
            var takenPeople = Set<Int>(), takenFaces = Set<Int>()
            for pair in pairs.sorted(by: { $0.distance < $1.distance }) where !takenPeople.contains(pair.person) && !takenFaces.contains(pair.face) {
                takenPeople.insert(pair.person); takenFaces.insert(pair.face)
                people[pair.person].seen.append((sample.time, sample.faces[pair.face]))
                people[pair.person].weight += sample.faces[pair.face].height
            }
            for (i, face) in sample.faces.enumerated() where !takenFaces.contains(i) {
                near.append(people.count)
                people.append(Person(seen: [(sample.time, face)], weight: face.height))
            }
        }
        // A face seen once or twice is mostly a mistake, unless there is nothing else.
        let steady = people.filter { $0.seen.count >= 3 }
        var chosen: [(time: Double, face: NormalizedRect)] = []
        let (start, end) = (samples.first?.time ?? 0, samples.last?.time ?? 0)
        for person in (steady.isEmpty ? people : steady).sorted(by: { $0.weight > $1.weight }) {
            var i = 0
            let free = person.seen.filter { seen in
                while i < chosen.count, chosen[i].time < seen.time { i += 1 }
                if i < chosen.count, chosen[i].time == seen.time { return false }
                return chosen.isEmpty || (i < chosen.count ? chosen[i].time : end) - (i > 0 ? chosen[i - 1].time : start) > Self.absence
            }
            if !free.isEmpty { chosen = (chosen + free).sorted { $0.time < $1.time } }
        }
        return chosen
    }
}
