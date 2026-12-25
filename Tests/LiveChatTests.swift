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

    func testClientOmitsEmptyVisitorDataAndSetsRequiredHeaders() async throws {
        let payload = Data(#"{"continuationContents":{"liveChatContinuation":{"continuations":[{"timedContinuationData":{"timeoutMs":3000,"continuation":"c2"}}],"actions":[]}}}"#.utf8)
        let batch = try await LiveChatClient.fetch(
            continuation:"c1",
            version:"2.20261222.00.00",
            visitor:"",
            apiKey:"AIzaTestKey",
            videoID:"abcdefghijk",
            language:"zh-Hans"
        ) { request in
            XCTAssertEqual(request.url?.absoluteString,"https://www.youtube.com/youtubei/v1/live_chat/get_live_chat?prettyPrint=false&key=AIzaTestKey")
            XCTAssertEqual(request.value(forHTTPHeaderField:"Origin"),"https://www.youtube.com")
            XCTAssertEqual(request.value(forHTTPHeaderField:"Referer"),"https://www.youtube.com/watch?v=abcdefghijk")
            XCTAssertEqual(request.value(forHTTPHeaderField:"X-YouTube-Client-Name"),"1")
            XCTAssertEqual(request.value(forHTTPHeaderField:"X-YouTube-Client-Version"),"2.20261222.00.00")
            XCTAssertNil(request.value(forHTTPHeaderField:"X-Goog-Visitor-Id"))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(request.httpBody)) as? ObjectMap)
            let client = try XCTUnwrap((body["context"] as? ObjectMap)?["client"] as? ObjectMap)
            XCTAssertNil(client["visitorData"])
            XCTAssertEqual(client["hl"] as? String,"zh-CN")
            let response = HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!
            return (payload,response)
        }
        XCTAssertEqual(batch.nextToken,"c2")
    }

    func testParseInitialPopoutPage() throws {
        let html = #"""
        <script>
        "INNERTUBE_CLIENT_VERSION": "2.20261222.01.00",
        "VISITOR_DATA": "Cgt0ZXN0",
        "INNERTUBE_API_KEY": "AIzaPopoutKey"
        </script>
        <script>window["ytInitialData"] = {"continuationContents":{"liveChatContinuation":{"continuations":[{"invalidationContinuationData":{"timeoutMs":5000,"continuation":"popout-c1"}}],"actions":[{"addChatItemAction":{"item":{"liveChatTextMessageRenderer":{"id":"p1","authorName":{"simpleText":"Sam"},"message":{"runs":[{"text":"Live now!"}]}}}}}]}}};</script>
        """#
        let initial = try LiveChatClient.parseInitialPage(html:html)
        XCTAssertEqual(initial.version,"2.20261222.01.00")
        XCTAssertEqual(initial.visitor,"Cgt0ZXN0")
        XCTAssertEqual(initial.apiKey,"AIzaPopoutKey")
        XCTAssertEqual(initial.batch.nextToken,"popout-c1")
        XCTAssertEqual(initial.batch.messages.map(\.text),["Live now!"])

        let replayHTML = html.replacingOccurrences(
            of:#""liveChatContinuation":{"continuations""#,
            with:#""liveChatContinuation":{"isReplay":true,"continuations""#
        )
        XCTAssertThrowsError(try LiveChatClient.parseInitialPage(html:replayHTML))
    }

    func testUnescapesVisitorDataAndExtractsInnerTubeContextAndErrors() throws {
        let html = #"""
        <script>
        ytcfg.set({
          "INNERTUBE_API_KEY": "AIzaCtxKey",
          "INNERTUBE_CONTEXT_CLIENT_NAME": 1,
          "INNERTUBE_CONTEXT": {
            "client": {
              "clientName": "WEB",
              "clientVersion": "2.20261222.09.00",
              "visitorData": "Cgt0ZXN0\u003d\u003d",
              "gl": "US",
              "originalUrl": "https://www.youtube.com/live_chat?is_popout=1&v=abcdefghijk"
            }
          },
          "VISITOR_DATA": "Cgt0ZXN0\u003d\u003d"
        });
        </script>
        <script>window["ytInitialData"] = {"continuationContents":{"liveChatContinuation":{"continuations":[{"invalidationContinuationData":{"timeoutMs":5000,"continuation":"ctx-c1"}}],"actions":[]}}};</script>
        """#
        let initial = try LiveChatClient.parseInitialPage(html:html)
        XCTAssertEqual(initial.visitor,"Cgt0ZXN0==")
        XCTAssertEqual(initial.clientContext["gl"],"US")
        XCTAssertEqual(initial.clientContext["originalUrl"],"https://www.youtube.com/live_chat?is_popout=1&v=abcdefghijk")
        XCTAssertEqual(initial.clientNameID,"1")
        XCTAssertEqual(FeedParser.jsonString(forKey:"VISITOR_DATA",in:html),"Cgt0ZXN0==")

        let errData = Data(#"{"error":{"code":400,"message":"Request contains an invalid argument."}}"#.utf8)
        XCTAssertEqual(LiveChatClient.errorMessage(from:errData),"Request contains an invalid argument.")
    }

    func testFetchContinuationPageURLAndParsing() async throws {
        let html = #"""
        <script>window["ytInitialData"] = {"continuationContents":{"liveChatContinuation":{"continuations":[{"timedContinuationData":{"timeoutMs":3000,"continuation":"html-next"}}],"actions":[{"addChatItemAction":{"item":{"liveChatTextMessageRenderer":{"id":"h1","authorName":{"simpleText":"Mia"},"message":{"runs":[{"text":"Via popout!"}]}}}}}]}}};</script>
        """#
        let page = try await LiveChatClient.fetchContinuationPage(continuation:"cont123",videoID:"abcdefghijk",language:"en") { request in
            XCTAssertEqual(request.httpMethod,"GET")
            XCTAssertEqual(request.url?.absoluteString,"https://www.youtube.com/live_chat?continuation=cont123")
            XCTAssertEqual(request.value(forHTTPHeaderField:"Referer"),"https://www.youtube.com/watch?v=abcdefghijk")
            let response = HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!
            return (Data(html.utf8),response)
        }
        XCTAssertEqual(page.batch.nextToken,"html-next")
        XCTAssertEqual(page.batch.messages.map(\.text),["Via popout!"])
    }

    func testStrictEncodingAndJSONParseInitialData() throws {
        XCTAssertEqual(LiveChatClient.strictQueryEncode("a+b/c=d"),"a%2Bb%2Fc%3Dd")
        let html = #"""
        <script>window["ytInitialData"] = JSON.parse('\x7b\x22continuationContents\x22:\x7b\x22liveChatContinuation\x22:\x7b\x22continuations\x22:\x5b\x7b\x22timedContinuationData\x22:\x7b\x22timeoutMs\x22:4000,\x22continuation\x22:\x22jp-next\x22\x7d\x7d\x5d,\x22actions\x22:\x5b\x5d\x7d\x7d\x7d');</script>
        """#
        let parsed = try LiveChatClient.parseInitialPage(html:html)
        XCTAssertEqual(parsed.batch.nextToken,"jp-next")
        XCTAssertEqual(parsed.batch.timeoutMs,4_000)
    }

    func testYtDlpContextClickTrackingAndPlayerOffset() async throws {
        let watchJSON = #"""
        {
          "contents": {
            "twoColumnWatchNextResults": {
              "conversationBar": {
                "liveChatRenderer": {
                  "continuations": [
                    { "reloadContinuationData": { "continuation": "watch-reload-1" } }
                  ]
                }
              }
            }
          }
        }
        """#
        let page = try FeedParser.parse(Data(watchJSON.utf8))
        XCTAssertEqual(page.liveChatReloadToken,"watch-reload-1")

        let rawContext = Data(#"{"client":{"clientName":"WEB","clientVersion":"2.20261223.00.00","visitorData":"CgtTest==","gl":"US","hl":"en"}}"#.utf8)
        let responsePayload = Data(#"{"continuationContents":{"liveChatContinuation":{"continuations":[{"invalidationContinuationData":{"timeoutMs":3000,"continuation":"c2","clickTrackingParams":"ctp-2"}}],"actions":[]}}}"#.utf8)
        let batch = try await LiveChatClient.fetch(
            continuation:"c1",
            version:"2.20261223.00.00",
            visitor:"CgtTest==",
            apiKey:"AIzaKey",
            videoID:"abcdefghijk",
            rawContextJSON:rawContext,
            clickTrackingParams:"ctp-1",
            playerOffsetMs:12_000
        ) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField:"X-Goog-Visitor-Id"),"CgtTest==")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(request.httpBody)) as? ObjectMap)
            let context = try XCTUnwrap(body["context"] as? ObjectMap)
            let clickTracking = try XCTUnwrap(context["clickTracking"] as? ObjectMap)
            XCTAssertEqual(clickTracking["clickTrackingParams"] as? String,"ctp-1")
            let playerState = try XCTUnwrap(body["currentPlayerState"] as? ObjectMap)
            XCTAssertEqual(playerState["playerOffsetMs"] as? String,"7000")
            let response = HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!
            return (responsePayload,response)
        }
        XCTAssertEqual(batch.nextToken,"c2")
        XCTAssertEqual(batch.clickTrackingParams,"ctp-2")
    }

    func testStateDeduplicationIsBoundedFIFO() {
        var state = LiveChatState()
        let overflow = LiveChatState.seenLimit + 10
        let batch = (0..<overflow).map {
            LiveChatMessage(id:"id-\($0)",author:"User",text:"msg \($0)")
        }
        state.apply(LiveChatBatch(messages:batch))
        XCTAssertEqual(state.messages.count,LiveChatState.limit)

        // Most recent IDs are still deduplicated.
        state.apply(LiveChatBatch(messages:[
            LiveChatMessage(id:"id-\(overflow - 1)",author:"User",text:"dup")
        ]))
        XCTAssertEqual(state.messages.last?.text,"msg \(overflow - 1)")

        // Evicted oldest ID is accepted again once outside the FIFO window.
        state.apply(LiveChatBatch(messages:[
            LiveChatMessage(id:"id-0",author:"User",text:"replayed")
        ]))
        XCTAssertEqual(state.messages.last?.id,"id-0")
    }

    func testErrorRecoveryClassificationAndRetryAfter() async {
        XCTAssertTrue(LiveChatError.http(401).isTerminal)
        XCTAssertTrue(LiveChatError.http(403).isTerminal)
        XCTAssertTrue(LiveChatError.rejected(403,"Forbidden").isTerminal)
        XCTAssertFalse(LiveChatError.http(500).isTerminal)
        XCTAssertFalse(LiveChatError.rateLimited(retryAfter:nil,message:nil).isTerminal)

        XCTAssertTrue(LiveChatError.http(400).shouldFallbackToInitialPage)
        XCTAssertTrue(LiveChatError.missingContinuation.shouldFallbackToInitialPage)
        XCTAssertTrue(LiveChatError.noInitialData.shouldFallbackToInitialPage)
        XCTAssertFalse(LiveChatError.http(429).shouldFallbackToInitialPage)
        XCTAssertFalse(LiveChatError.http(503).shouldFallbackToInitialPage)
        XCTAssertFalse(LiveChatError.network.shouldFallbackToInitialPage)

        do {
            _ = try await LiveChatClient.fetchContinuationPage(continuation:"c1",videoID:"abcdefghijk") { request in
                let response = HTTPURLResponse(
                    url:request.url!,
                    statusCode:429,
                    httpVersion:nil,
                    headerFields:["Retry-After":"12"]
                )!
                return (Data(),response)
            }
            XCTFail("Expected rateLimited error")
        } catch let error as LiveChatError {
            XCTAssertEqual(error.statusCode,429)
            XCTAssertEqual(error.shortCode,"http-429")
            XCTAssertEqual(error.retryDelaySeconds(attempt:1),12)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testAutoScrollMetricsAndFollowState() {
        let short = LiveChatScrollMetrics(contentOffsetY:-60,contentHeight:80,containerHeight:200,topInset:60,bottomInset:20)
        XCTAssertEqual(short.distanceFromBottom,0,accuracy:0.01)

        let bottom = LiveChatScrollMetrics(contentOffsetY:820,contentHeight:1000,containerHeight:200,topInset:60,bottomInset:20)
        XCTAssertEqual(bottom.distanceFromBottom,0,accuracy:0.01)

        var state = LiveChatFollowState()

        // Zero container height waits for layout.
        XCTAssertEqual(state.geometryChanged(
            LiveChatScrollMetrics(contentOffsetY:0,contentHeight:600,containerHeight:0,topInset:0,bottomInset:0),
            hasMessages:true
        ),.none)
        XCTAssertFalse(state.didInitialScroll)

        // Initial load jumps directly to the bottom.
        XCTAssertEqual(state.geometryChanged(
            LiveChatScrollMetrics(contentOffsetY:0,contentHeight:900,containerHeight:300,topInset:0,bottomInset:0),
            hasMessages:true
        ),.jump)
        XCTAssertTrue(state.followLatest)
        XCTAssertTrue(state.didInitialScroll)

        // Reach bottom, then incremental message arrives -> animates.
        XCTAssertEqual(state.geometryChanged(
            LiveChatScrollMetrics(contentOffsetY:600,contentHeight:900,containerHeight:300,topInset:0,bottomInset:0),
            hasMessages:true
        ),.none)
        XCTAssertEqual(state.geometryChanged(
            LiveChatScrollMetrics(contentOffsetY:600,contentHeight:948,containerHeight:300,topInset:0,bottomInset:0),
            hasMessages:true
        ),.animate)

        // Container resize (e.g., rotation to landscape) snaps cleanly to keep bottom pinned.
        XCTAssertEqual(state.geometryChanged(
            LiveChatScrollMetrics(contentOffsetY:648,contentHeight:948,containerHeight:240,topInset:0,bottomInset:0),
            hasMessages:true
        ),.jump)

        // New batch arriving while user flicked slightly down at bottom does NOT cancel following.
        XCTAssertEqual(state.geometryChanged(
            LiveChatScrollMetrics(contentOffsetY:708,contentHeight:948,containerHeight:240,topInset:0,bottomInset:0),
            hasMessages:true
        ),.none)
        state.userScrollChanged(true)
        XCTAssertEqual(state.geometryChanged(
            LiveChatScrollMetrics(contentOffsetY:708,contentHeight:1010,containerHeight:240,topInset:0,bottomInset:0),
            hasMessages:true
        ),.none)
        XCTAssertTrue(state.followLatest)

        // User drags upward past threshold -> pauses auto-scroll.
        XCTAssertEqual(state.geometryChanged(
            LiveChatScrollMetrics(contentOffsetY:600,contentHeight:1010,containerHeight:240,topInset:0,bottomInset:0),
            hasMessages:true
        ),.none)
        XCTAssertFalse(state.followLatest)
        state.userScrollChanged(false)
        XCTAssertFalse(state.followLatest)
        XCTAssertEqual(state.actionForNewMessage(hasMessages:true),.none)

        // Scrolling back near the bottom resumes auto-scroll.
        XCTAssertEqual(state.geometryChanged(
            LiveChatScrollMetrics(contentOffsetY:750,contentHeight:1010,containerHeight:240,topInset:0,bottomInset:0),
            hasMessages:true
        ),.none)
        XCTAssertTrue(state.followLatest)
        XCTAssertEqual(state.actionForNewMessage(hasMessages:true),.animate)

        // Explicit jumpToLatest and reset restore initial behavior.
        state.userScrollChanged(true)
        _ = state.geometryChanged(
            LiveChatScrollMetrics(contentOffsetY:400,contentHeight:1010,containerHeight:240,topInset:0,bottomInset:0),
            hasMessages:true
        )
        XCTAssertFalse(state.followLatest)
        state.jumpToLatest()
        XCTAssertTrue(state.followLatest)
        state.reset()
        XCTAssertTrue(state.followLatest)
        XCTAssertFalse(state.didInitialScroll)
    }

    func testOverlayLayoutDefaultsClampingAndResizing() {
        let fullScreen = LiveChatOverlayLayout(
            container:LiveChatOverlaySize(width:852,height:393),
            safeInsets:LiveChatOverlayInsets(top:0,leading:59,bottom:21,trailing:59)
        )

        // Default panel matches the original trailing placement and height between controls.
        let defaultPanel = fullScreen.defaultPanelFrame
        XCTAssertEqual(defaultPanel.width,852 * 0.34,accuracy:0.01)
        XCTAssertEqual(defaultPanel.minY,54,accuracy:0.01)
        XCTAssertEqual(defaultPanel.height,393 - 54 - 69,accuracy:0.01)
        XCTAssertEqual(defaultPanel.maxX,852 - 67,accuracy:0.01)

        // Panel stays clamped inside safe area margins on all four sides.
        let panelSize = LiveChatOverlaySize(width:defaultPanel.width,height:defaultPanel.height)
        let tooFarTopLeft = fullScreen.clampedOrigin(x:-200,y:-100,size:panelSize)
        XCTAssertEqual(tooFarTopLeft.x,65,accuracy:0.01)
        XCTAssertEqual(tooFarTopLeft.y,8,accuracy:0.01)

        let tooFarBottomRight = fullScreen.clampedOrigin(x:2000,y:2000,size:panelSize)
        XCTAssertEqual(tooFarBottomRight.x,787 - defaultPanel.width,accuracy:0.01)
        XCTAssertEqual(tooFarBottomRight.y,366 - defaultPanel.height,accuracy:0.01)

        // Normalized position preserves edge pinning across container resize.
        let leftNormalized = fullScreen.normalized(from:tooFarTopLeft,size:panelSize)
        XCTAssertEqual(leftNormalized.x,0,accuracy:0.001)
        XCTAssertEqual(leftNormalized.y,0,accuracy:0.001)

        let sideBySide = LiveChatOverlayLayout(
            container:LiveChatOverlaySize(width:528,height:393),
            safeInsets:LiveChatOverlayInsets(top:0,leading:0,bottom:0,trailing:0)
        )
        let resizedPanel = sideBySide.panelFrame(normalized:leftNormalized)
        XCTAssertEqual(resizedPanel.minX,8,accuracy:0.01)
        XCTAssertEqual(resizedPanel.minY,8,accuracy:0.01)
        XCTAssertEqual(resizedPanel.width,210,accuracy:0.01)

        // Default collapsed button anchors near the panel's top-trailing corner and stays draggable.
        let defaultButton = fullScreen.defaultButtonFrame(relativeTo:defaultPanel)
        XCTAssertEqual(defaultButton.width,LiveChatOverlayLayout.buttonSize,accuracy:0.01)
        XCTAssertEqual(defaultButton.height,LiveChatOverlayLayout.buttonSize,accuracy:0.01)
        XCTAssertGreaterThanOrEqual(defaultButton.minX,fullScreen.dragBounds.minX)
        XCTAssertLessThanOrEqual(defaultButton.maxX,fullScreen.dragBounds.maxX)
        XCTAssertGreaterThanOrEqual(defaultButton.minY,fullScreen.dragBounds.minY)
        XCTAssertLessThanOrEqual(defaultButton.maxY,fullScreen.dragBounds.maxY)

        let customButtonNorm = fullScreen.normalized(
            from:LiveChatOverlayPoint(x:0,y:999),
            size:LiveChatOverlaySize(width:LiveChatOverlayLayout.buttonSize,height:LiveChatOverlayLayout.buttonSize)
        )
        let movedButton = fullScreen.buttonFrame(normalized:customButtonNorm,panelFrame:defaultPanel)
        XCTAssertEqual(movedButton.minX,65,accuracy:0.01)
        XCTAssertEqual(movedButton.maxY,366,accuracy:0.01)

        // Zero-size container does not crash or produce negative dimensions.
        let empty = LiveChatOverlayLayout(
            container:LiveChatOverlaySize(width:0,height:0),
            safeInsets:LiveChatOverlayInsets(top:0,leading:0,bottom:0,trailing:0)
        )
        XCTAssertEqual(empty.defaultPanelFrame.width,0,accuracy:0.01)
        XCTAssertEqual(empty.defaultPanelFrame.height,0,accuracy:0.01)
        let emptyNorm = empty.normalized(from:LiveChatOverlayPoint(x:50,y:50),size:LiveChatOverlaySize(width:44,height:44))
        XCTAssertTrue(emptyNorm.x.isFinite && emptyNorm.y.isFinite)
    }
}
