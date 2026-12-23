import XCTest
@testable import Tuba

final class CatalogCoalescingTests: XCTestCase {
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

        let result = try await surviving.value
        XCTAssertEqual(result.description,"shared")
        let total = await counter.value()
        XCTAssertEqual(total,1)
    }
}
