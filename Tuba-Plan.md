# Tuba for iOS

**Proposed build plan · iOS 26+ · SwiftUI · GitHub Actions · Personal sideloading**

The first build should answer one question. Can you open a YouTube link, start a video without a platform ad, lock your iPhone, and finish listening without touching the phone again? Test that experience on a real iPhone before building the rest of the client.

## 1. Playback feasibility

Apple supports screen-off playback for native media apps. [YouTube's API policies](https://developers.google.com/youtube/terms/developer-policies#i.-additional-prohibitions) prohibit API clients from blocking ads and running a background player. [YouTube also says](https://support.google.com/youtube/answer/14129599?hl=en) ad blocking violates its terms and may cause playback to be blocked. Sideloading changes how the app is installed. Those restrictions still apply.

For the requested experience, evaluate an **unofficial, on-device integration** in a signed-out prototype. It can break when YouTube changes its service. Keep the app usable without a personal Google account, a public proxy or a server to maintain. Never silently send viewing activity to an external resolver.

1. Build a single screen with a paste button, a player, a two-item queue and playback diagnostics. Accept watch, share and Shorts URLs, including start times. Validate the host and video ID. Reject malformed links.
2. Test an owned HLS sample first to isolate iOS audio behavior. Then test real public YouTube videos on Wi-Fi and cellular. A sample alone cannot validate the product.
3. Evaluate [b5i/YouTubeKit](https://github.com/b5i/YouTubeKit) first for browsing and playback metadata. Compare [alexeichhorn/YouTubeKit](https://github.com/alexeichhorn/YouTubeKit) separately for native playback if needed. Both use the same package and module name. Test them in separate builds and select one dependency before integration. If the playback-only library wins, plan a separate catalog adapter and prove search and pagination before committing to it.
4. Prefer playable HLS with synchronized audio and video, then a compatible combined file. Record resolution, captions, seek behavior and startup time. Separate video and audio tracks need further work. Do not promise 1080p, HDR or 4K based on a video-only format listing.
5. Distinguish unavailable, sign-in required, unsupported format, timeout and service changes. For an expired source, refresh once and restore position. Respect access restrictions. Offer an explicit **Open in YouTube** action with a timestamp when possible. This handoff does not count as successful Tuba playback.

### Built-in ad blocking

| Surface | Planned behavior | Verification |
| --- | --- | --- |
| Home, Search and Up Next | Exclude entries explicitly identified as promotions when mapping feed items. Preserve normal videos, including creator sponsorships. | Mixed test feeds must retain order, page correctly and never show a blank ad slot. |
| Before and during video | Pass only the selected program media to the native player. Exclude separately identified ad items from the queue. | Observe real starts and mid-roll opportunities. Record ads, delays, stalls and false skips separately. |
| Ads embedded in the program stream | Treat indistinguishable segments as an unresolved limitation. Avoid guessing from durations or cutting legitimate footage. | Report affected videos as failing the ad-free target. |
| Creator sponsor reads | Optional, separate opt-in SponsorBlock integration after core playback works. Include undo and explain the third-party lookup. | Verify that disabling it prevents lookups and skips. |

**Decision to proceed.** Run 20 public on-demand videos twice, once on each network. Include long videos and clips with observed ad opportunities in a comparison session. Target at least 38 of 40 successful starts, no observed platform ads, no skipped program content and no false success from an external handoff. Log the comparison conditions because ad delivery varies. Without observed ad opportunities, label the ad test inconclusive. Repeat on a later day before committing to the provider. Report live streams and Shorts separately.

If the integration fails, retain the native player and repeat the same tests with the second provider. If neither works, revisit the product scope. The supported alternative is a discovery and queue app that opens [YouTube Premium](https://support.google.com/youtube/answer/6308116?hl=en) for eligible playback. That alternative does not provide built-in blocking or independent screen-off playback in Tuba.

## 2. How Tuba should feel

Use an OLED-black dark theme, a system light theme, white typography in dark mode and a single warm red accent for progress and selection. Give the video and thumbnails the visual priority. Use [native Liquid Glass](https://developer.apple.com/videos/play/wwdc2025/323/) on navigation and controls. Leave text, comment rows and thumbnails on solid backgrounds.

| Surface | Interaction |
| --- | --- |
| Home | Continue Watching first when relevant, then a clean thumbnail feed with channel, title, age and duration. Long-press for Play Next, Save, Share and Hide. |
| Shorts | Vertical paging with one active player. Preload the next poster. Pause the previous clip before advancing. Allow hiding the tab. |
| Subscriptions | A channel strip and chronological uploads with All, Unwatched and Live filters. Separate local follows from synced subscriptions. |
| Library | History, Watch Later, playlists, queue and settings. Label device-only lists clearly. |
| Search | Dedicated system search tab, suggestions, filters, recent searches and paginated results. Preserve the query and scroll position when returning. |
| Watch | Edge-to-edge video, title, channel and actions. Present chapters, comments and queue in resizable sheets. Double-tap to seek ten seconds, swipe down to minimize, tap to expand. |

Use a SwiftUI `TabView` with independent navigation stacks, `tabBarMinimizeBehavior(.onScrollDown)` and [`tabViewBottomAccessory`](https://developer.apple.com/documentation/swiftui/tabviewbottomaccessoryplacement) for the mini-player. Show artwork, title, progress, play/pause and next when expanded. Keep play/pause visible when collapsed. Move between views without restarting playback. Support Dynamic Type, VoiceOver, Reduce Motion and Reduce Transparency. Test portrait, landscape and small screens.

## 3. Implementation boundaries

Start with one app target, unit tests and UI tests. Keep the following components in Swift folders until a separate package has a clear benefit.

| Component | Responsibility |
| --- | --- |
| Catalog | Map provider data into Tuba video, channel, playlist and comment models. Own pagination, promotion filtering and cancellation. Keep provider-specific types out of SwiftUI. |
| PlaybackSource | Resolve a video ID into media options, expiry and available capabilities. Return typed failures. Never persist temporary stream URLs. |
| PlaybackCoordinator | Own one long-lived AVPlayer, the queue, active item, playback position and transitions between inline, full screen, mini-player and Picture in Picture. Discard late results after another selection. |
| AudioSession | Manage audio activation, route changes, interruptions, Now Playing metadata and remote commands. |
| LibraryStore | Persist follows, saved IDs, playlists, history, settings and resume points locally using SwiftData. Provide clear-history, private viewing and export options. |
| Features | Build screens from observable state. Use structured concurrency and cancel work when views disappear. Keep expensive parsing and image decoding off the main thread. |

### Screen-off playback contract

- Enable the [audio background mode](https://developer.apple.com/documentation/avfoundation/configuring-your-app-for-media-playback) and set `AVAudioSession` to `.playback`. Activate only when playback starts. Set the player's [background policy](https://developer.apple.com/documentation/avfoundation/avplayeraudiovisualbackgroundplaybackpolicy/continuesifpossible) to `.continuesIfPossible`.
- Keep the same active item through screen lock. Publish artwork, duration, elapsed time and playback rate through `MPNowPlayingInfoCenter`. Route lock-screen, Control Center and headset commands through `MPRemoteCommandCenter`.
- Pause on headphone disconnection. Resume after an interruption only if the system allows it and the user was playing before it. Save progress periodically and on pause or item change.
- On a physical iPhone, run three 30-minute locked sessions covering speaker, Bluetooth and a queue transition. Verify play, pause, seek, next, an interruption, headphone removal and unlock. Require no unexpected stops, duplicate audio or position resets. Measure locked data use and battery before adding any audio-only optimization.

## 4. Delivery order and parity

| Milestone | Deliverable | Exit test |
| --- | --- | --- |
| 0.1 · Install | Shared Xcode scheme, SwiftUI shell, fixture player and unsigned IPA workflow | Install from Windows, play the fixture, then install a second build over it without losing saved data. |
| 0.2 · Playback | Link input, provider comparison, ad filtering, queue and background audio | Pass both the real-video and locked-phone tests above. |
| 0.3 · Daily viewing | Home, Search, channels, subscriptions, local library, watch screen and glass mini-player | Search, play, minimize, browse another channel and return without restarting. Relaunch and resume from history. |
| 0.4 · Player controls | Captions, chapters, quality, speed, autoplay controls, repeat, sleep timer, AirPlay and Picture in Picture | Display only available options. Test subtitles, seeking, rotation, casting via AirPlay and returning from Picture in Picture. |
| 0.5 · Discovery and community | Shorts, live streams, premieres, related videos, comments, replies and sharing | Verify one active audio source, live reconnect, comment pagination and accurate shared timestamps. |
| 0.6 · Account features | Evaluate supported sign-in and account actions independently. Prioritize synced follows, likes, playlists, comment posting and replies. | Require explicit user actions, successful readback, logout and clearing account data. Keep local mode functional if access is unavailable. |
| 1.0 · Release candidate | Performance, accessibility, device testing, recovery and release notes | Publish a capability table for this build listing native, local-only, opens in YouTube, unavailable and untested features. |

**Parity means tracking each workflow.** Local Watch Later and history do not sync automatically. The [Data API revision history](https://developers.google.com/youtube/data/revision_history) documents restrictions on both. Do not assume that official API authentication can be combined with the unofficial playback path. Never ask for passwords or pasted session cookies. Use Keychain for any supported credentials.

Track personalized ranking, notification delivery, live chat and moderation, Google Cast, offline downloads, memberships, purchases, rentals, creator uploads, editing and Studio analytics separately. For each, verify provider access and signing requirements before implementation. Start with explicit handoffs for unavailable actions. Exact recommendations and paid entitlements remain service-controlled. A local queue or an external link does not establish full parity.

## 5. GitHub Actions and Windows installation

Work in [pdmIV/Tuba](https://github.com/pdmIV/Tuba). Use a checked-in Xcode project and shared Tuba scheme, or generate both from a pinned XcodeGen specification for Windows-first development. Prefer XcodeGen for the initial build. Keep the bundle ID stable across upgrades. Commit the Swift package lockfile and pin workflow actions to reviewed revisions.

1. **Verify** on pull requests and pushes to main. Use [macos-26](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md), select an installed Xcode 26 version explicitly and print the actual SDK and simulator versions. Fail clearly if the pinned toolchain disappears. Run unit and UI tests on an available iOS 26 simulator with deterministic fixtures.
2. **Package** after successful checks on main, version tags and manual runs. Build Release for `generic/platform=iOS` with the device SDK and `CODE_SIGNING_ALLOWED=NO`. Place the device app at `Payload/Tuba.app` and zip the Payload folder as `Tuba-<version>-<build>-unsigned.ipa`. Keep Apple credentials off GitHub.
3. **Validate** the archive root, Info.plist, bundle identifier, version, minimum OS, audio background mode and arm64 iPhoneOS executable. Fail if simulator binaries, private credentials or unexpected provisioning files appear. Upload the IPA, checksum and build summary as workflow artifacts. Retain symbols separately for crash diagnosis.
4. **Install** by extracting the GitHub artifact ZIP on Windows, then locally signing and installing the contained IPA with [Sideloadly](https://sideloadly.io/) or [AltStore Classic](https://faq.altstore.io/altstore-classic/your-altstore). Reuse the same Apple account and effective bundle identifier for updates. With a free account, enable automatic refresh before the seven-day signing period expires. Test a clean install, refresh and upgrade.
5. **Release** versioned artifacts only after real-device tests. Keep default workflow permissions read-only. Give only a tagged release job permission to attach files to a GitHub Release if release publishing is enabled.

## 6. Speed and reliability targets

Use these proposed targets to judge the first measurements. Choose a specific iPhone model and OS build as the baseline. Test Release builds on the same device. Record median and 95th percentile times over at least 30 runs per condition.

| Metric | Initial target | How to reach it |
| --- | --- | --- |
| Cold launch to usable cached feed | p95 under 1 second | Render cached rows immediately, then refresh in the background. |
| Tap to visible player | p95 under 150 ms | Present the poster and controls immediately while resolving media. |
| Tap to first moving frame | Median under 2 seconds on stable Wi-Fi | Measure total time including provider waits. Track resolution, buffering and rendering separately. |
| Feed scrolling | Under 1% missed frame deadlines on the baseline device | Downsample thumbnails, bound the memory and disk cache, coalesce duplicate requests and prefetch one screen ahead. |
| Switching tabs and videos | No duplicate audio or retained inactive players after 50 switches | Inspect memory, observer lifetimes and canceled tasks in Instruments. |

Keep service-dependent playback tests separate from reproducible CI tests. Include fixture cases for empty pages, unknown items, missing captions, stale source URLs and failed requests. Keep diagnostics local and remove URLs, tokens and account details from logs. If a provider update regresses playback, pin the last working version where possible and rerun the same device matrix.
