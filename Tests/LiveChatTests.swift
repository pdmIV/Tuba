import XCTest
@testable import Tuba

final class LiveChatTests: XCTestCase {
    func testInitialTokenPrefersLiveChatAndSkipsReplays() throws {
        let liveJSON = #"""
        {
          "conversationBar": {
            "liveChatRenderer": {
              "continuations": [
                { "reloadContinuationData": { "continuation": "default-token" } }
              ],
              "header": {
                "liveChatHeaderRenderer": {
                  "viewSelector": {
                    "sortFilterSubMenuRenderer": {
                      "subMenuItems": [
                        {
                          "title": "Top chat",
                          "continuation": { "reloadContinuationData": { "continuation": "top-token" } }
                        },
                        {
                          "title": "Live chat",
                          "continuation": { "reloadContinuationData": { "continuation": "live-token" } }
                        }
                      ]
                    }
                  }
                }
              }
            }
          }
        }
        """#
        let page = try FeedParser.parse(Data(liveJSON.utf8))
        XCTAssertEqual(page.liveChatToken,"live-token")

        let replayJSON = #"""
        {
          "conversationBar": {
            "liveChatRenderer": {
              "isReplay": true,
              "continuations": [
                { "reloadContinuationData": { "continuation": "replay-token" } }
              ]
            }
          }
        }
        """#
        let replay = try FeedParser.parse(Data(replayJSON.utf8))
        XCTAssertNil(replay.liveChatToken)
    }

    func testParseMessagesEmojisBadgesAndDeletions() throws {
        let json = #"""
        {
          "continuationContents": {
            "liveChatContinuation": {
              "continuations": [
                { "invalidationContinuationData": { "timeoutMs": 500, "continuation": "next-token" } }
              ],
              "header": {
                "liveChatHeaderRenderer": {
                  "viewSelector": {
                    "sortFilterSubMenuRenderer": {
                      "subMenuItems": [
                        {
                          "title": "Top chat",
                          "continuation": { "reloadContinuationData": { "continuation": "top-next" } }
                        },
                        {
                          "title": "Live chat",
                          "continuation": { "reloadContinuationData": { "continuation": "live-next" } }
                        }
                      ]
                    }
                  }
                }
              },
              "actions": [
                {
                  "addChatItemAction": {
                    "item": {
                      "liveChatTextMessageRenderer": {
                        "id": "m1",
                        "timestampUsec": "1734918000000000",
                        "authorExternalChannelId": "UCauthor1",
                        "authorName": { "simpleText": "Alice" },
                        "authorBadges": [
                          { "liveChatAuthorBadgeRenderer": { "icon": { "iconType": "MODERATOR" }, "tooltip": "Moderator" } },
                          { "liveChatAuthorBadgeRenderer": { "tooltip": "Member (6 months)" } }
                        ],
                        "message": {
                          "runs": [
                            { "text": "Hello " },
                            { "emoji": { "emojiId": "🔥", "isCustomEmoji": false } },
                            { "text": " " },
                            { "emoji": { "emojiId": "custom", "isCustomEmoji": true, "shortcuts": [":hype:"] } }
                          ]
                        }
                      }
                    }
                  }
                },
                {
                  "addChatItemAction": {
                    "item": {
                      "liveChatPaidMessageRenderer": {
                        "id": "m2",
                        "authorExternalChannelId": "UCauthor2",
                        "authorName": { "simpleText": "Bob" },
                        "purchaseAmountText": { "simpleText": "$5.00" },
                        "message": { "runs": [{ "text": "Great stream!" }] }
                      }
                    }
                  }
                },
                {
                  "addChatItemAction": {
                    "item": {
                      "liveChatMembershipItemRenderer": {
                        "id": "m3",
                        "authorName": { "simpleText": "Carol" },
                        "headerSubtext": { "simpleText": "Welcome to Channel!" }
                      }
                    }
                  }
                },
                {
                  "addChatItemAction": {
                    "item": {
                      "liveChatSponsorshipsGiftPurchaseAnnouncementRenderer": {
                        "id": "m4",
                        "header": {
                          "liveChatSponsorshipsHeaderRenderer": {
                            "authorName": { "simpleText": "Dan" },
                            "primaryText": { "runs": [{ "text": "Gifted 5 memberships" }] }
                          }
                        }
                      }
                    }
                  }
                },
                {
                  "markChatItemAsDeletedAction": { "targetItemId": "m-removed" }
                },
                {
                  "markChatItemsByAuthorAsDeletedAction": { "externalChannelId": "UCbanned" }
                }
              ]
            }
          }
        }
        """#
        let batch = try LiveChatParser.parse(Data(json.utf8))
        XCTAssertEqual(batch.nextToken,"next-token")
        XCTAssertEqual(batch.timeoutMs,LiveChatParser.minimumPollMs)
        XCTAssertEqual(batch.modeTokens[.live],"live-next")
        XCTAssertEqual(batch.modeTokens[.top],"top-next")
        XCTAssertEqual(batch.messages.count,4)
        XCTAssertEqual(batch.messages[0].text,"Hello 🔥 :hype:")
        XCTAssertEqual(batch.messages[0].badges,[.moderator,.member])
        XCTAssertNotNil(batch.messages[0].timestamp)
        XCTAssertEqual(batch.messages[1].kind,.superChat)
        XCTAssertEqual(batch.messages[1].amount,"$5.00")
        XCTAssertEqual(batch.messages[2].kind,.membership)
        XCTAssertEqual(batch.messages[2].header,"Welcome to Channel!")
        XCTAssertEqual(batch.messages[3].kind,.gift)
        XCTAssertEqual(batch.messages[3].header,"Gifted 5 memberships")
        XCTAssertEqual(batch.deletedIDs,["m-removed"])
        XCTAssertEqual(batch.deletedAuthorIDs,["UCbanned"])
    }

    func testStateDeduplicatesDeletesAndCapsMessages() {
        var state = LiveChatState()
        state.apply(LiveChatBatch(messages:[
            LiveChatMessage(id:"1",author:"A",authorID:"U1",text:"hi"),
            LiveChatMessage(id:"1",author:"A",authorID:"U1",text:"duplicate"),
            LiveChatMessage(id:"2",author:"B",authorID:"U2",text:"bye"),
            LiveChatMessage(id:"3",author:"C",authorID:"U3",text:"stay")
        ]))
        XCTAssertEqual(state.messages.map(\.id),["1","2","3"])

        state.apply(LiveChatBatch(deletedIDs:["1"],deletedAuthorIDs:["U2"]))
        XCTAssertEqual(state.messages.map(\.id),["3"])

        let flood = (0..<(LiveChatState.limit + 20)).map {
            LiveChatMessage(id:"msg-\($0)",author:"User",text:"line \($0)")
        }
        state.apply(LiveChatBatch(messages:flood))
        XCTAssertEqual(state.messages.count,LiveChatState.limit)
        XCTAssertEqual(state.messages.last?.id,"msg-\(LiveChatState.limit + 19)")
    }

    func testClientRequestAndErrorHandling() async throws {
        let payload = Data(#"{"continuationContents":{"liveChatContinuation":{"continuations":[{"timedContinuationData":{"timeoutMs":4000,"continuation":"c2"}}],"actions":[]}}}"#.utf8)
        let batch = try await LiveChatClient.fetch(
            continuation:"c1",
            version:"2.20261201.00.00",
            visitor:"vis",
            language:"en"
        ) { request in
            XCTAssertEqual(request.url?.absoluteString,"https://www.youtube.com/youtubei/v1/live_chat/get_live_chat?prettyPrint=false")
            XCTAssertEqual(request.httpMethod,"POST")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(request.httpBody)) as? ObjectMap)
            XCTAssertEqual(body["continuation"] as? String,"c1")
            let client = try XCTUnwrap((body["context"] as? ObjectMap)?["client"] as? ObjectMap)
            XCTAssertEqual(client["clientName"] as? String,"WEB")
            XCTAssertEqual(client["clientVersion"] as? String,"2.20261201.00.00")
            XCTAssertEqual(client["visitorData"] as? String,"vis")
            XCTAssertEqual(client["hl"] as? String,"en")
            let response = HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!
            return (payload,response)
        }
        XCTAssertEqual(batch.nextToken,"c2")
        XCTAssertEqual(batch.timeoutMs,4_000)

        do {
            _ = try await LiveChatClient.fetch(continuation:"c1",version:"1.0",visitor:"") { request in
                let response = HTTPURLResponse(url:request.url!,statusCode:403,httpVersion:nil,headerFields:nil)!
                return (Data(),response)
            }
            XCTFail("Expected HTTP error")
        } catch LiveChatError.http(403) {}
    }

    func testTimeoutClamping() {
        XCTAssertEqual(LiveChatParser.clampTimeout(nil),LiveChatParser.defaultPollMs)
        XCTAssertEqual(LiveChatParser.clampTimeout(0),LiveChatParser.minimumPollMs)
        XCTAssertEqual(LiveChatParser.clampTimeout(60_000),LiveChatParser.maximumPollMs)
        XCTAssertEqual(LiveChatParser.clampTimeout(3_500),3_500)
    }
}
