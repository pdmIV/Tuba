import XCTest
@testable import Tuba

final class NotificationsTests: XCTestCase {
    @MainActor func testRulesMergeOrderingAndReadState() throws {
        let suite = "NotificationsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }

        let store = NotificationCenterStore(ephemeral:false,storage:defaults)
        XCTAssertTrue(store.rule(for:"UC1234567890123456789012").enabled)
        store.setRule(ChannelNotificationRule(uploads:false,livestreams:true),for:"UC1234567890123456789012")
        XCTAssertFalse(store.rule(for:"UC1234567890123456789012").uploads)
        XCTAssertTrue(store.rule(for:"UC1234567890123456789012").livestreams)

        let reloaded = NotificationCenterStore(ephemeral:false,storage:defaults)
        XCTAssertFalse(reloaded.rule(for:"UC1234567890123456789012").uploads)

        let older = Date(timeIntervalSince1970:1_700_000_000)
        let newer = Date(timeIntervalSince1970:1_700_001_000)
        let upload = AppNotification(id:"upload:1",kind:.upload,clip:Clip(id:"aaaaaaaaaaa",title:"New video"),
                                     title:"New video",subtitle:"Creator",timestamp:newer)
        let live = AppNotification(id:"live:1",kind:.livestream,clip:Clip(id:"bbbbbbbbbbb",title:"Live stream",live:true),
                                   title:"Live stream",subtitle:"Creator · Live now",timestamp:older)
        let reply = AppNotification(id:"reply:1",kind:.reply,clip:Clip(id:"ccccccccccc",title:"Reply"),
                                    title:"Alex replied",subtitle:"Alex",snippet:"Nice video!",timestamp:older)
        reloaded.merge([upload,reply,live,upload])
        XCTAssertEqual(reloaded.items.map(\.id),["live:1","upload:1","reply:1"])
        XCTAssertEqual(reloaded.unreadCount,3)

        reloaded.markRead("live:1")
        XCTAssertEqual(reloaded.unreadCount,2)
        reloaded.markAllRead()
        XCTAssertEqual(reloaded.unreadCount,0)

        XCTAssertTrue(NotificationFilter.live.matches(live))
        XCTAssertFalse(NotificationFilter.live.matches(upload))
        XCTAssertTrue(NotificationFilter.replies.matches(reply))
        XCTAssertTrue(NotificationFilter.uploads.matches(upload))
    }

    func testCommentReplyParserFiltersSelfAndInvalidVideos() throws {
        let json = #"""
        {
          "items": [
            {
              "id": "t1",
              "snippet": { "videoId": "abcdefghijk" },
              "replies": {
                "comments": [
                  {
                    "id": "r1",
                    "snippet": {
                      "authorDisplayName": "Me",
                      "authorChannelId": { "value": "UC_ME" },
                      "textOriginal": "Own reply",
                      "publishedAt": "2026-12-22T12:00:00Z"
                    }
                  },
                  {
                    "id": "r2",
                    "snippet": {
                      "authorDisplayName": "Jordan",
                      "authorChannelId": { "value": "UC_OTHER" },
                      "textOriginal": "Great point!",
                      "publishedAt": "2026-12-22T12:05:00Z"
                    }
                  }
                ]
              }
            },
            {
              "id": "t2",
              "snippet": { "videoId": "bad" },
              "replies": {
                "comments": [
                  {
                    "id": "r3",
                    "snippet": {
                      "authorDisplayName": "Pat",
                      "textOriginal": "Should be ignored"
                    }
                  }
                ]
              }
            }
          ]
        }
        """#
        let parsed = try CommentReplyParser.parse(Data(json.utf8),ownChannelID:"UC_ME")
        XCTAssertEqual(parsed.count,1)
        XCTAssertEqual(parsed.first?.id,"reply:r2")
        XCTAssertEqual(parsed.first?.title,"Jordan replied")
        XCTAssertEqual(parsed.first?.snippet,"Great point!")
        XCTAssertEqual(parsed.first?.clip.id,"abcdefghijk")
    }
}
