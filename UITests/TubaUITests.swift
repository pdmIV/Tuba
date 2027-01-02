import XCTest
import UIKit

final class TubaUITests: XCTestCase {
    @MainActor func testLaunchAndSave() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture"]
        app.launch()
        let save = app.buttons["save-fixture"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        save.tap()
        XCTAssertTrue(app.buttons["saved-fixture"].waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testCollaboratorsExpandAndCollapse() {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-collaborators"]
        app.launch()
        let toggle = app.buttons["collaborator-toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout:15))
        let stats = app.staticTexts["321K · 17h ago"].firstMatch
        XCTAssertTrue(stats.waitForExistence(timeout:5))
        let last = app.staticTexts["Percussion"].firstMatch
        XCTAssertFalse(last.exists)
        toggle.tap()
        XCTAssertTrue(last.waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["Winds"].firstMatch.exists)
        XCTAssertTrue(stats.exists)
        toggle.tap()
        XCTAssertTrue(last.waitForNonExistence(timeout:5))
        XCTAssertTrue(app.buttons["Play Orchestra"].firstMatch.exists)
    }

    @MainActor func testClassicMiniPlayer() {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-classicMiniPlayer","YES"]
        app.launch()
        let video = app.buttons["Play The art of sound"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout:15))
        video.tap()
        let minimize = app.buttons["Minimize"].firstMatch
        XCTAssertTrue(minimize.waitForExistence(timeout:10))
        minimize.tap()
        let bar = app.buttons["classic-mini-player"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["Close player"].firstMatch.isHittable)
        bar.tap()
        XCTAssertTrue(minimize.waitForExistence(timeout:5))
    }

    @MainActor func testNativeMovie() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-classicMiniPlayer","NO"]
        app.launch()
        let video = app.buttons["Play The art of sound"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout:15))
        video.tap()
        let minimize = app.buttons["Minimize"].firstMatch
        XCTAssertTrue(minimize.waitForExistence(timeout:10))
        XCTAssertTrue(app.buttons["Full screen"].firstMatch.waitForExistence(timeout:15))
        minimize.tap()
        let pause = app.buttons["Pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout:10))
        pause.tap()
        let resume = app.buttons["Play"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout:5))
        resume.tap()
        XCTAssertTrue(pause.waitForExistence(timeout:5))
        app.buttons["Close player"].firstMatch.tap()
        XCTAssertTrue(pause.waitForNonExistence(timeout:5))
        // Replacing a playing item must not reuse its old status observation.
        XCTAssertTrue(video.waitForExistence(timeout:5))
        video.tap()
        XCTAssertTrue(app.buttons["Full screen"].firstMatch.waitForExistence(timeout:15))
        minimize.tap()
        XCTAssertTrue(pause.waitForExistence(timeout:10))
        let floating = app.buttons["Expand player"].firstMatch
        XCTAssertTrue(floating.waitForExistence(timeout:5))
        let screen = app.frame
        let home = app.buttons["Home"].firstMatch
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(home.waitForExistence(timeout:5))
            let gap = home.frame.minY - floating.frame.maxY
            XCTAssertGreaterThanOrEqual(gap,-4)
            XCTAssertLessThan(gap,40,"The tab bar clearance should only be applied once")
        }
        let center = floating.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.65))
        let upperLeft = app.coordinate(withNormalizedOffset:CGVector(dx:0.2,dy:0.2))
        center.press(forDuration:0.8,thenDragTo:upperLeft,withVelocity:.slow,thenHoldForDuration:0.2)
        XCTAssertTrue(floating.waitForExistence(timeout:3))
        XCTAssertLessThan(floating.frame.midX,screen.midX)
        XCTAssertLessThan(floating.frame.midY,screen.midY)
        XCTAssertFalse(minimize.exists)

        let lowerRight = app.coordinate(withNormalizedOffset:CGVector(dx:0.8,dy:0.8))
        floating.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.65))
            .press(forDuration:0.05,thenDragTo:lowerRight,withVelocity:.fast,thenHoldForDuration:0)
        XCTAssertTrue(floating.waitForExistence(timeout:3))
        XCTAssertGreaterThan(floating.frame.midX,screen.midX)
        XCTAssertGreaterThan(floating.frame.midY,screen.midY)
        XCTAssertFalse(minimize.exists)

        floating.tap()
        XCTAssertTrue(minimize.waitForExistence(timeout:5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor func testWatchFullScreen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture", "-theme", "Dark"]
        app.launch()
        let video = app.buttons["Play The art of sound"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout:15))
        video.tap()
        let expand = app.buttons["Full screen"].firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout:15))
        expand.tap()
        let shrink = app.buttons["Exit full screen"].firstMatch
        XCTAssertTrue(shrink.waitForExistence(timeout:4))
        XCTAssertFalse(app.buttons["watch-title"].exists)
        XCTAssertTrue(shrink.waitForNonExistence(timeout:8))
        app.coordinate(withNormalizedOffset:CGVector(dx:0.25,dy:0.45)).tap()
        XCTAssertTrue(shrink.waitForExistence(timeout:4))
        shrink.tap()
        XCTAssertTrue(app.buttons["watch-title"].waitForExistence(timeout:5))
        let shot = XCTAttachment(screenshot:app.screenshot())
        shot.name = "Watch after exiting full screen"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testWatchActions() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture"]
        app.launch()
        let video = app.buttons["Play The art of sound"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout:15))
        video.tap()
        let title = app.buttons["watch-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout:10))
        let pause = app.buttons["Pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout:8))
        pause.tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout:5))
        XCTAssertFalse(app.navigationBars["Local movie"].exists)
        XCTAssertFalse(app.buttons["Queue 0"].exists)
        let more = app.buttons["More"].firstMatch
        for name in ["Like","Dislike","Comments","Share","Save","More"] {
            let action = app.buttons[name].firstMatch
            XCTAssertTrue(action.isHittable,name)
            XCTAssertGreaterThanOrEqual(action.frame.width,44)
            XCTAssertGreaterThanOrEqual(action.frame.height,44)
            XCTAssertEqual(action.frame.midY,more.frame.midY,accuracy:3)
        }
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Saved"].firstMatch.waitForExistence(timeout:4))
        title.tap()
        XCTAssertTrue(app.navigationBars["Video details"].waitForExistence(timeout:5))
        let format = app.descendants(matching:.any)["playback-format"].firstMatch
        XCTAssertTrue(format.waitForExistence(timeout:8))
        XCTAssertEqual(format.label,"Format, Local movie")
        app.buttons["Done"].firstMatch.tap()
        more.tap()
        let enqueue = app.buttons["Add to queue"].firstMatch
        XCTAssertTrue(enqueue.waitForExistence(timeout:5))
        XCTAssertTrue(enqueue.wait(for:\.isHittable,toEqual:true,timeout:5))
        enqueue.tap()
        XCTAssertTrue(enqueue.waitForNonExistence(timeout:5))
        let queue = app.buttons["Queue 1"].firstMatch
        if !queue.waitForExistence(timeout:6) {
            XCTFail("Queue did not update. " + app.debugDescription)
            return
        }
        more.tap()
        app.buttons["Close player"].firstMatch.tap()
        XCTAssertTrue(video.waitForExistence(timeout:5))
        XCTAssertFalse(title.exists)
    }

    @MainActor func testNoEmptyGlassBarInLibrary() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture", "-theme", "Dark"]
        app.launch()
        let library = app.buttons["Library"].firstMatch
        XCTAssertTrue(library.waitForExistence(timeout:15))
        library.tap()
        XCTAssertTrue(app.buttons["New playlist"].firstMatch.waitForExistence(timeout:8))
        XCTAssertFalse(app.buttons["Close player"].firstMatch.exists)
        // The empty accessory has no accessibility elements. Sample the blank
        // Library background one tab-height above the buttons, as well.
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot:shot)
        attachment.name = "Library without playback"
        attachment.lifetime = .keepAlways
        add(attachment)
        let image = try XCTUnwrap(shot.image.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        let area = CGRect(x: app.frame.midX - 8, y: library.frame.midY - 72, width:16,height:10)
            .applying(CGAffineTransform(scaleX:scale,y:scale))
        let sample = try XCTUnwrap(image.cropping(to:area))
        var gray = [UInt8](repeating:0,count:16)
        try gray.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data:bytes.baseAddress,width:4,height:4,
                bitsPerComponent:8,bytesPerRow:4,space:CGColorSpaceCreateDeviceGray(),
                bitmapInfo:CGImageAlphaInfo.none.rawValue))
            context.draw(sample,in:CGRect(x:0,y:0,width:4,height:4))
        }
        XCTAssertLessThan(gray.map(Int.init).reduce(0,+) / gray.count, 12, "Unexpected glass above the tab bar")
    }

    @MainActor func testSingleFullScreenShort() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture", "-hideShorts", "NO","-directShorts","NO"]
        app.launch()
        let tab = app.buttons["Shorts"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout:15))
        tab.tap()
        let first = app.buttons["Play Short First Short"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout:10))
        first.tap()
        let title = app.staticTexts["short-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout:10))
        XCTAssertEqual(title.label,"First Short")
        let home = app.buttons["shorts-home"].firstMatch
        XCTAssertLessThan(title.frame.maxY,home.frame.minY)
        XCTAssertLessThan(title.frame.maxY,app.buttons["Fit video"].frame.minY)
        XCTAssertEqual(app.staticTexts.matching(identifier:"short-title").count,1)
        app.swipeUp()
        let changed = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == 'Second Short'"),object:title)
        XCTAssertEqual(XCTWaiter.wait(for:[changed],timeout:8),.completed)
        XCTAssertEqual(app.staticTexts.matching(identifier:"short-title").count,1)
        XCTAssertFalse(app.buttons["Close Shorts"].exists)
        app.buttons["Fit video"].tap()
        XCTAssertTrue(app.buttons["Fill screen"].exists)
        XCTAssertLessThan(title.frame.maxY,home.frame.minY)
        app.swipeDown()
        let back = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == 'First Short'"),object:title)
        XCTAssertEqual(XCTWaiter.wait(for:[back],timeout:8),.completed)
        app.buttons["Shorts gallery"].tap()
        XCTAssertTrue(first.waitForExistence(timeout:8))
        first.tap()
        XCTAssertTrue(title.waitForExistence(timeout:8))
        app.buttons["shorts-home"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Play The art of sound"].firstMatch.waitForExistence(timeout:8))
    }

    @MainActor func testEditableSearchResultsAndHomeReturn() {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture"]
        app.launch()
        let search = app.buttons["Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout:15))
        search.tap()
        let query = app.textFields["search-query"].firstMatch
        XCTAssertTrue(query.waitForExistence(timeout:5))
        query.tap()
        query.typeText("piano\n")
        let result = app.buttons["Play The art of sound"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout:8))
        XCTAssertEqual(query.value as? String,"piano")
        XCTAssertFalse(app.buttons["New search"].exists)
        XCTAssertFalse(app.navigationBars.buttons.firstMatch.exists)
        query.tap()
        query.typeText("s")
        app.buttons["Submit search"].firstMatch.tap()
        XCTAssertTrue(result.waitForExistence(timeout:8))
        XCTAssertEqual(query.value as? String,"pianos")
        app.buttons["Clear search"].firstMatch.tap()
        XCTAssertTrue(result.waitForNonExistence(timeout:5))
        query.typeText("jazz\n")
        XCTAssertTrue(result.waitForExistence(timeout:8))
        app.buttons["Home"].firstMatch.tap()
        XCTAssertTrue(search.waitForExistence(timeout:8))
    }

    @MainActor func testDirectShortsAndTopSearch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-directShorts","YES","-hideShorts","NO"]
        app.launch()
        let search = app.buttons["Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout:15))
        XCTAssertLessThan(search.frame.midY,app.frame.midY)
        app.buttons["Shorts"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["short-title"].firstMatch.waitForExistence(timeout:10))
        app.buttons["shorts-home"].firstMatch.tap()
        XCTAssertTrue(search.waitForExistence(timeout:8))
    }

    @MainActor func testHomeHeaderScroll() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-long-home"]
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        let home = app.buttons["Home"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:15))
        XCTAssertTrue(home.waitForExistence(timeout:6))
        app.swipeUp()
        XCTAssertTrue(settings.waitForNonExistence(timeout:6))
        XCTAssertTrue(home.wait(for:\.isHittable,toEqual:false,timeout:6))
        // Reveal well before returning to the beginning of the feed.
        let middle = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.45))
        let lower = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.55))
        middle.press(forDuration:0.05,thenDragTo:lower,withVelocity:.slow,thenHoldForDuration:0.2)
        XCTAssertTrue(settings.waitForExistence(timeout:6))
        XCTAssertTrue(home.wait(for:\.isHittable,toEqual:true,timeout:6))
        lower.press(forDuration:0.05,thenDragTo:middle,withVelocity:.slow,thenHoldForDuration:0.2)
        XCTAssertTrue(home.wait(for:\.isHittable,toEqual:false,timeout:6))
        app.swipeDown()
        XCTAssertTrue(home.wait(for:\.isHittable,toEqual:true,timeout:6))
    }

    @MainActor func testExploreGridAndTopicNavigation() {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture"]
        app.launch()
        let explore = app.segmentedControls.buttons["Explore"].firstMatch
        XCTAssertTrue(explore.waitForExistence(timeout:15))
        XCTAssertTrue(explore.wait(for:\.isHittable,toEqual:true,timeout:15))
        let gaming = app.descendants(matching:.any)["explore-gaming"].firstMatch
        XCTAssertFalse(gaming.exists)
        explore.tap()
        XCTAssertTrue(gaming.waitForExistence(timeout:15))
        for _ in 0..<3 where !gaming.isHittable { app.swipeUp() }
        XCTAssertTrue(gaming.wait(for:\.isHittable,toEqual:true,timeout:15))
        gaming.tap()
        XCTAssertTrue(app.navigationBars["Gaming"].waitForExistence(timeout:15))
    }

    @MainActor func testReturnHomeAndRefresh() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-long-home"]
        app.launch()
        let first = app.buttons["Play Movie 0"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout:15))
        app.swipeUp()
        app.swipeUp()
        XCTAssertFalse(first.exists && first.isHittable)
        let middle = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.45))
        let lower = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.55))
        middle.press(forDuration:0.05,thenDragTo:lower,withVelocity:.slow,thenHoldForDuration:0.2)
        let home = app.buttons["Home"].firstMatch
        XCTAssertTrue(home.wait(for:\.isHittable,toEqual:true,timeout:6))
        home.doubleTap()
        XCTAssertTrue(first.waitForExistence(timeout:8))
        XCTAssertTrue(first.wait(for:\.isHittable,toEqual:true,timeout:8))
        // A fast swipeDown can settle a still-decelerating list without ever
        // engaging the refresh control. Drag slowly and hold past the threshold
        // like a real pull-to-refresh.
        let top = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.35))
        let bottom = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.85))
        top.press(forDuration:0.05,thenDragTo:bottom,withVelocity:.slow,thenHoldForDuration:0.5)
        XCTAssertTrue(app.buttons["Play Refreshed 0"].firstMatch.waitForExistence(timeout:8))
    }

    @MainActor func testMusicSwitchesCatalogs() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-fixture"]
        app.launch()
        // The tab bar can appear before the initial Home layout settles.
        let home = app.buttons["Play The art of sound"].firstMatch
        XCTAssertTrue(home.wait(for:\.isHittable,toEqual:true,timeout:15),"Home fixture did not become interactive")
        let music = app.buttons["Music"].firstMatch
        XCTAssertTrue(music.wait(for:\.isHittable,toEqual:true,timeout:10),"Music tab was not tappable")
        music.tap()
        let mixes = app.segmentedControls["music-mix"].firstMatch
        if !mixes.waitForExistence(timeout:5),home.isHittable,music.isHittable {
            // Retry only if the first tap left us on Home.
            music.tap()
        }
        guard mixes.waitForExistence(timeout:10) else {
            let visible = app.buttons.allElementsBoundByIndex.filter { $0.isHittable }.map { $0.label }
            XCTFail("Music picker missing. Visible buttons: \(visible)")
            return
        }
        var previous:XCUIElement?
        for name in ["Quick picks","Radio","Discover"] {
            let segment = mixes.buttons[name].firstMatch
            XCTAssertTrue(segment.wait(for:\.isHittable,toEqual:true,timeout:10),"Missing \(name) segment")
            if previous != nil { segment.tap() }
            let track = app.buttons["Play \(name) fixture"].firstMatch
            XCTAssertTrue(track.wait(for:\.isHittable,toEqual:true,timeout:10),"Missing playable \(name) track")
            if let previous {
                XCTAssertTrue(previous.waitForNonExistence(timeout:5),"Previous catalog remained visible after selecting \(name)")
            }
            previous = track
        }
    }

    @MainActor func testWatchHistoryShortcutShowsProfileLimit() {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-flowHistoryLimit","2000"]
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:10))
        settings.tap()
        let history = app.descendants(matching:.any)["settings-watch-history"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout:6))
        history.tap()
        XCTAssertTrue(app.sliders["Takeout videos to use"].firstMatch.waitForExistence(timeout:6))
    }

    @MainActor func testWatchRotation() throws {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launchArguments = ["-fixture"]
        app.launch()
        let video = app.buttons["Play The art of sound"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout:15))
        video.tap()
        let title = app.buttons["watch-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout:8))
        XCTAssertTrue(app.buttons["Full screen"].firstMatch.waitForExistence(timeout:15))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(title.waitForNonExistence(timeout:8))
        let exit = app.buttons["Exit full screen"].firstMatch
        XCTAssertTrue(exit.waitForNonExistence(timeout:8))
        let frame = app.screenshot().image
        if frame.size.width / frame.size.height > 16.0 / 9.0 {
            // The local landscape fixture fills the display height on wide phones.
            // Sample away from the home indicator and the letterboxing at the sides.
            let image = try XCTUnwrap(frame.cgImage)
            let sample = try XCTUnwrap(image.cropping(to:CGRect(x:CGFloat(image.width) * 0.35,
                y:CGFloat(image.height) * 0.99,width:4,height:4)))
            var pixel:UInt8 = 0
            try withUnsafeMutableBytes(of:&pixel) { buffer in
                let context = try XCTUnwrap(CGContext(data:buffer.baseAddress,width:1,height:1,
                    bitsPerComponent:8,bytesPerRow:1,space:CGColorSpaceCreateDeviceGray(),
                    bitmapInfo:CGImageAlphaInfo.none.rawValue))
                context.draw(sample,in:CGRect(x:0,y:0,width:1,height:1))
            }
            XCTAssertGreaterThan(pixel,15,"Landscape video should extend through the bottom safe area")
        }
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(title.waitForExistence(timeout:8))
    }

    @MainActor func testShortReplies() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-theme","OLED Black","-hideShorts","NO","-directShorts","NO"]
        app.launch()
        let shorts = app.buttons["Shorts"].firstMatch
        XCTAssertTrue(shorts.waitForExistence(timeout:15))
        shorts.tap()
        let first = app.buttons["Play Short First Short"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout:8))
        first.tap()
        let comments = app.buttons["Comments"].firstMatch
        XCTAssertTrue(comments.waitForExistence(timeout:8))
        comments.tap()
        let replies = app.buttons["1 reply"].firstMatch
        XCTAssertTrue(replies.waitForExistence(timeout:8))
        replies.tap()
        XCTAssertTrue(app.staticTexts["First reply"].firstMatch.waitForExistence(timeout:5))
        app.buttons["Hide replies"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["First reply"].firstMatch.waitForNonExistence(timeout:5))
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(comments.waitForExistence(timeout:5))
    }

    @MainActor func testFlowTasteNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-flowNeuro","YES","-private","NO"]
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:15))
        XCTAssertTrue(settings.wait(for:\.isHittable,toEqual:true,timeout:15))
        settings.tap()
        let taste = app.buttons["flow-taste"].firstMatch
        XCTAssertTrue(taste.waitForExistence(timeout:15))
        XCTAssertTrue(taste.wait(for:\.isHittable,toEqual:true,timeout:15))
        taste.tap()
        XCTAssertTrue(app.navigationBars["Your taste"].waitForExistence(timeout:15))
        let interests = app.buttons["Interests and searches"].firstMatch
        XCTAssertTrue(interests.waitForExistence(timeout:15))
        for _ in 0..<3 where !interests.isHittable { app.swipeUp() }
        XCTAssertTrue(interests.wait(for:\.isHittable,toEqual:true,timeout:15))
        interests.tap()
        XCTAssertTrue(app.buttons["Choose starting interests"].firstMatch.waitForExistence(timeout:15))
        XCTAssertTrue(app.switches["Follow recent interests"].firstMatch.exists)
    }

    @MainActor func testMusicTasteNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-flowNeuro","YES","-private","NO"]
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:15))
        settings.tap()
        let taste = app.buttons["flow-taste"].firstMatch
        XCTAssertTrue(taste.waitForExistence(timeout:8))
        taste.tap()
        XCTAssertTrue(app.navigationBars["Your taste"].waitForExistence(timeout:8))
        let music = app.buttons["Music taste and mixes"].firstMatch
        for _ in 0..<3 where !music.isHittable { app.swipeUp() }
        XCTAssertTrue(music.isHittable)
        music.tap()
        XCTAssertTrue(app.navigationBars["Music taste"].waitForExistence(timeout:8))
        XCTAssertTrue(app.descendants(matching:.any)["music-on-repeat"].firstMatch.waitForExistence(timeout:8))
        XCTAssertTrue(app.descendants(matching:.any)["music-rhythm-0"].firstMatch.waitForExistence(timeout:8))
    }

    @MainActor func testAIIntegrationAndTasteBadges() {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture","-flowNeuro","YES","-private","NO"]
        app.launch()
        func open(_ name:String) {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout:10))
            if !button.wait(for:\.isHittable,toEqual:true,timeout:2) { app.swipeUp() }
            XCTAssertTrue(button.wait(for:\.isHittable,toEqual:true,timeout:5))
            button.tap()
        }
        open("Settings")
        open("AI Integration")
        XCTAssertTrue(app.navigationBars["AI Integration"].waitForExistence(timeout:8))
        XCTAssertTrue(app.descendants(matching:.any)["Transcript summaries"].firstMatch.waitForExistence(timeout:5))
        XCTAssertTrue(app.descendants(matching:.any)["Chapter generation"].firstMatch.waitForExistence(timeout:5))
        app.navigationBars["AI Integration"].buttons.firstMatch.tap()
        open("flow-taste")
        open("taste-badges")
        XCTAssertTrue(app.navigationBars["Taste badges"].waitForExistence(timeout:8))
        XCTAssertTrue(app.staticTexts["Curator"].waitForExistence(timeout:8))
        open("Choose interests")
        XCTAssertTrue(app.navigationBars["Interests"].waitForExistence(timeout:8))
    }

    @MainActor func testPerformanceSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture"]
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:15))
        settings.tap()
        let performance = app.buttons["settings-performance"].firstMatch
        for _ in 0..<6 where !performance.exists || !performance.isHittable { app.swipeUp() }
        XCTAssertTrue(performance.isHittable)
        performance.tap()
        XCTAssertTrue(app.navigationBars["Performance"].waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["Play a video to see startup times."].firstMatch.exists)
    }

    @MainActor func testSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture", "-history"]
        app.launch()
        let shelf = app.staticTexts["Continue watching"].firstMatch
        XCTAssertTrue(shelf.waitForExistence(timeout:15))
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:15))
        settings.tap()
        let toggle = app.switches["Show Continue Watching"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout:8))
        let done = app.buttons["Done"].firstMatch
        func flip() {
            for _ in 0..<3 where !toggle.exists || !toggle.isHittable { app.swipeUp() }
            toggle.coordinate(withNormalizedOffset:CGVector(dx:0.9,dy:0.5)).tap()
            done.tap()
            XCTAssertTrue(settings.waitForExistence(timeout:8))
        }
        flip()
        XCTAssertTrue(shelf.waitForNonExistence(timeout:5))
        settings.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout:6))
        flip()
        XCTAssertTrue(shelf.waitForExistence(timeout:6))
        settings.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout:6))
        let colorButton = app.buttons["Colors"].firstMatch
        for _ in 0..<3 where !colorButton.exists || !colorButton.isHittable { app.swipeUp() }
        colorButton.tap()
        let colors = app.navigationBars["Colors"]
        XCTAssertTrue(colors.waitForExistence(timeout:5))
        let reset = app.buttons["reset-all-colors"].firstMatch
        for _ in 0..<4 {
            if reset.exists && reset.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(reset.wait(for:\.isHittable,toEqual:true,timeout:5),
                      "Reset all colors should be reachable in the Colors form")
        colors.buttons.firstMatch.tap()
        let account = app.buttons["youtube-account"].firstMatch
        for _ in 0..<3 where !account.exists || !account.isHittable { app.swipeDown() }
        XCTAssertTrue(account.waitForExistence(timeout:6))
        account.tap()
        XCTAssertTrue(app.textFields["oauth-client"].firstMatch.waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["Sign in with Google"].firstMatch.isEnabled)
    }

    @MainActor func testOpeningPublicVideo() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture", "-public-video"]
        app.launch()
        let video = app.buttons["Play Me at the zoo"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 15))
        video.tap()
        let minimize = app.buttons["Minimize"].firstMatch
        XCTAssertTrue(minimize.waitForExistence(timeout: 10))
        // Exercise artwork delivery, late metadata and any unavailable-stream UI.
        let exited = XCTNSPredicateExpectation(predicate: NSPredicate(format: "state == %d", XCUIApplication.State.notRunning.rawValue), object: app)
        XCTAssertEqual(XCTWaiter.wait(for:[exited],timeout:7), .timedOut)
        XCTAssertEqual(app.state, .runningForeground)
        if !minimize.exists {
            app.coordinate(withNormalizedOffset:CGVector(dx:0.23,dy:0.17)).tap()
            XCTAssertTrue(minimize.waitForExistence(timeout:3))
        }
        minimize.tap()
        XCTAssertTrue(app.buttons["Close player"].firstMatch.waitForExistence(timeout:5))
    }
}
