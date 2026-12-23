import XCTest
@testable import Tuba

final class CommentsTests: XCTestCase {
    func testDiscussionFeedStateDeduplicatesAndAdvancesCursor() {
        var state = DiscussionFeedState()
        let first = DiscussionPage(rows:[
            DiscussionItem(id:"a",author:"Alice",text:"First"),
            DiscussionItem(id:"b",author:"Bob",text:"Second")
        ],next:"cursor-1")
        XCTAssertEqual(state.append(first),2)
        XCTAssertEqual(state.rows.map(\.id),["a","b"])
        XCTAssertEqual(state.cursor,"cursor-1")

        let second = DiscussionPage(rows:[
            DiscussionItem(id:"b",author:"Bob",text:"Duplicate"),
            DiscussionItem(id:"c",author:"Carol",text:"Third")
        ],next:"cursor-2")
        XCTAssertEqual(state.append(second),1)
        XCTAssertEqual(state.rows.map(\.id),["a","b","c"])
        XCTAssertEqual(state.cursor,"cursor-2")

        // A page containing only duplicates stops pagination to prevent loops.
        let repeatPage = DiscussionPage(rows:[
            DiscussionItem(id:"c",author:"Carol",text:"Duplicate")
        ],next:"cursor-3")
        XCTAssertEqual(state.append(repeatPage),0)
        XCTAssertNil(state.cursor)
    }

    func testDiscussionFeedStateStopsWhenCursorRepeatsOrEnds() {
        var state = DiscussionFeedState()
        _ = state.append(DiscussionPage(rows:[DiscussionItem(id:"a",author:"A",text:"One")],next:"same"))
        XCTAssertEqual(state.cursor,"same")

        _ = state.append(DiscussionPage(rows:[DiscussionItem(id:"b",author:"B",text:"Two")],next:"same"))
        XCTAssertNil(state.cursor)

        state.reset()
        XCTAssertTrue(state.rows.isEmpty)
        XCTAssertNil(state.cursor)
    }
}
