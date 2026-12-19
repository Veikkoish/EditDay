import EditDayCore
import Testing

@Suite struct PlaybackSeekQueueTests {
    @Test func rapidPreviewsKeepFinalPreciseSeek() throws {
        var queue = PlaybackSeekQueue()
        let submitted = queue.submit(time: 0, precise: false)
        let first = try #require(submitted)
        for i in 1...100 {
            let preview = queue.submit(time: Double(i), precise: false)
            #expect(preview == nil)
        }
        let precise = queue.submit(time: 100.25, precise: true)
        #expect(precise == nil)
        #expect(queue.isSeeking)
        let completed = queue.complete(id: first.id)
        let final = try #require(completed)
        #expect(final.time == 100.25 && final.precise && final.id != first.id)
        let stale = queue.complete(id: first.id)
        #expect(stale == nil)
        #expect(queue.isSeeking)
        let done = queue.complete(id: final.id)
        #expect(done == nil)
        #expect(!queue.isSeeking)
    }

    @Test func resetProtectsNewRequestFromOldCompletion() throws {
        var queue = PlaybackSeekQueue()
        let submitted = queue.submit(time: 1, precise: true)
        let old = try #require(submitted)
        _ = queue.submit(time: 2, precise: false)
        queue.reset()
        let replacement = queue.submit(time: 3, precise: true)
        let new = try #require(replacement)
        #expect(new.id != old.id)
        let stale = queue.complete(id: old.id)
        #expect(stale == nil)
        #expect(queue.isSeeking)
        let done = queue.complete(id: new.id)
        #expect(done == nil)
        #expect(!queue.isSeeking)
    }

    @Test func invalidTimesAreIgnored() throws {
        var queue = PlaybackSeekQueue()
        for time in [-1, Double.nan, .infinity, -.infinity] {
            let invalid = queue.submit(time: time, precise: true)
            #expect(invalid == nil)
        }
        #expect(!queue.isSeeking)
        let submitted = queue.submit(time: 1, precise: false)
        let first = try #require(submitted)
        _ = queue.submit(time: .nan, precise: true)
        let done = queue.complete(id: first.id)
        #expect(done == nil)
        #expect(!queue.isSeeking)
    }
}
