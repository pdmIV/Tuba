import XCTest
@testable import Tuba

final class CatalogCoalescingTests: XCTestCase {
    func testPublicMetadataExpiryAndCapacity() {
        let now = Date()
        var cache = PublicVideoMetadata(capacity:1)
        let media = PublicMedia(id:"a",status:"OK",title:nil,category:"Music",tags:["tag"],published:now,live:false)
        let card = Clip(id:"related",title:"Related")
        cache.store(media,related:[card],now:now)
        XCTAssertEqual(cache.value("a",now:now)?.related,[card])
        XCTAssertNil(cache.value("a",now:now.addingTimeInterval(300))?.related)
        XCTAssertEqual(cache.value("a",now:now)?.live,false)
        XCTAssertNil(cache.value("a",now:now.addingTimeInterval(45))?.live)
        XCTAssertEqual(cache.value("a",now:now.addingTimeInterval(45))?.tags,["tag"])
        XCTAssertNil(cache.value("a",now:now.addingTimeInterval(86400))?.category)
        XCTAssertEqual(cache.value("a",now:now.addingTimeInterval(86400))?.published,now)
        XCTAssertNil(cache.value("a",now:now.addingTimeInterval(7*86400)))
        cache.store(PublicMedia(id:"b",status:"OK",title:nil),now:now)
        XCTAssertNil(cache.value("a",now:now))
    }

    func testShortRaceToleratesRecoverableFailure() async throws {
        let winner:Int = try await firstPlayable(page:{
            try? await Task.sleep(for:.milliseconds(20))
            return 42
        },primary:{ throw URLError(.timedOut) })
        XCTAssertEqual(winner,42)
    }

    func testShortRaceReturnsBeforeUncooperativeLoser() async throws {
        let start = ContinuousClock.now
        let blocked = Task { try? await Task.sleep(for:.seconds(3)) }
        defer { blocked.cancel() }
        let result:Int = try await firstPlayable(page:{ 7 },primary:{
            _ = await blocked.value
            return 9
        })
        XCTAssertEqual(result,7)
        XCTAssertLessThan(start.duration(to:.now),.seconds(2))
    }

    private actor Counter {
        var count = 0
        func increment() -> Int {
            count += 1
            return count
        }
        func value() -> Int { count }
    }

    func testConcurrentWatchRequestsShareSingleFetchAndClearAfterCompletion() async throws {
        let coalescer = WatchPageCoalescer()
        let counter = Counter()

        async let first = coalescer.run(key:"abcdefghijk") {
            let n = await counter.increment()
            try await Task.sleep(for:.milliseconds(80))
            return Page(description:"call-\(n)")
        }
        async let second = coalescer.run(key:"abcdefghijk") {
            let n = await counter.increment()
            try await Task.sleep(for:.milliseconds(80))
            return Page(description:"call-\(n)")
        }
        let (p1,p2) = try await (first,second)
        XCTAssertEqual(p1.description,"call-1")
        XCTAssertEqual(p2.description,"call-1")
        let afterConcurrent = await counter.value()
        XCTAssertEqual(afterConcurrent,1)

        // Completed pages are not cached; a subsequent request performs a fresh fetch.
        let p3 = try await coalescer.run(key:"abcdefghijk") {
            let n = await counter.increment()
            return Page(description:"call-\(n)")
        }
        XCTAssertEqual(p3.description,"call-2")
    }

    func testCancellingOneListenerKeepsSharedFetchAlive() async throws {
        let coalescer = WatchPageCoalescer()
        let counter = Counter()

        let cancelled = Task {
            try await coalescer.run(key:"12345678901") {
                _ = await counter.increment()
                try await Task.sleep(for:.milliseconds(120))
                return Page(description:"shared")
            }
        }
        let surviving = Task {
            try await Task.sleep(for:.milliseconds(20))
            return try await coalescer.run(key:"12345678901") {
                _ = await counter.increment()
                return Page(description:"should-not-run")
            }
        }

        try await Task.sleep(for:.milliseconds(50))
        cancelled.cancel()

        do {
            _ = try await cancelled.value
            XCTFail("Cancelled listener returned a page")
        } catch is CancellationError {}
        let result = try await surviving.value
        XCTAssertEqual(result.description,"shared")
        let total = await counter.value()
        XCTAssertEqual(total,1)
    }
}
