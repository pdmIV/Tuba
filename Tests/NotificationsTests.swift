import XCTest
@testable import Tuba

final class NotificationsTests: XCTestCase {
    @MainActor func testDeferredArchivePreservesEarlyEdits() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let item = AppNotification(id:"upload:1",kind:.upload,clip:Clip(id:"aaaaaaaaaaa",title:"Title"),
                                   title:"Title",subtitle:"Creator",timestamp:Date())
        NotificationCenterStore(ephemeral:false,storage:defaults).merge([item])
        let early = NotificationCenterStore(ephemeral:false,storage:defaults,deferArchive:true)
        early.markRead(item.id)
        await early.loadArchive()
        XCTAssertEqual(early.items.map(\.id),[item.id])
        let next = NotificationCenterStore(ephemeral:false,storage:defaults,deferArchive:true)
        XCTAssertTrue(next.items.isEmpty)
        await next.loadArchive()
        XCTAssertEqual(next.items.map(\.id),[item.id])
        XCTAssertEqual(next.unreadCount,0)
    }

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

    func testInboxRepliesAndTruncatedThreads() throws {
        let threadsJSON = Data(#"""
        {
          "items": [
            {
              "id": "t_truncated",
              "snippet": { "videoId": "abcdefghijk", "totalReplyCount": 9 },
              "replies": { "comments": [ { "id": "r1", "snippet": { "textOriginal": "one" } } ] }
            },
            {
              "id": "t_complete",
              "snippet": { "videoId": "lmnopqrstuv", "totalReplyCount": 1 },
              "replies": { "comments": [ { "id": "r2", "snippet": { "textOriginal": "two" } } ] }
            }
          ]
        }
        """#.utf8)
        let truncated = try CommentReplyParser.threadsNeedingFullReplies(threadsJSON)
        XCTAssertEqual(truncated.count,1)
        XCTAssertEqual(truncated[0].id,"t_truncated")
        XCTAssertEqual(truncated[0].videoID,"abcdefghijk")

        let now = Date(timeIntervalSince1970:1_800_000_000)
        let inboxJSON = Data(#"""
        {
          "actions": [{"openPopupAction":{"popup":{"multiPageMenuRenderer":{"sections":[{"multiPageMenuNotificationSectionRenderer":{"items":[
            {"notificationRenderer":{
              "notificationId": "n1",
              "shortMessage": {"simpleText": "Alex replied: \"Totally agree!\""},
              "sentTimeText": {"simpleText": "2 hours ago"},
              "navigationEndpoint": {
                "commandMetadata": {"webCommandMetadata": {"url": "/watch?v=abcdefghijk&lc=UgxReply123"}},
                "watchEndpoint": {"videoId": "abcdefghijk"}
              }
            }},
            {"notificationRenderer":{
              "notificationId": "n2",
              "shortMessage": {"simpleText": "Creator uploaded: New Episode"},
              "sentTimeText": {"simpleText": "1 hour ago"},
              "navigationEndpoint": {
                "commandMetadata": {"webCommandMetadata": {"url": "/watch?v=lmnopqrstuv"}},
                "watchEndpoint": {"videoId": "lmnopqrstuv"}
              }
            }}
          ]}}]}}}}]
        }
        """#.utf8)
        let inbox = try CommentReplyParser.parseInbox(inboxJSON,now:now)
        XCTAssertEqual(inbox.count,1)
        XCTAssertEqual(inbox[0].id,"reply:UgxReply123")
        XCTAssertEqual(inbox[0].kind,.reply)
        XCTAssertEqual(inbox[0].subtitle,"Alex")
        XCTAssertEqual(inbox[0].snippet,"Totally agree!")
        XCTAssertEqual(inbox[0].clip.id,"abcdefghijk")
        XCTAssertEqual(inbox[0].timestamp,now.addingTimeInterval(-7200))
    }
}
