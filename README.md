# Tuba

A SwiftUI video client for iOS 26 and later. The app runs signed out, keeps its library on the device and uses one native player across the watch screen and mini-player.

## Install from Windows

1. Open [Tuba iOS builds](https://github.com/pdmIV/Tuba/actions/workflows/ios.yml) while signed in to GitHub. Open a successful build on main.
2. Download the **Tuba-iOS** artifact and extract the ZIP. It contains an unsigned IPA and SHA256.txt. In PowerShell, compare `Get-FileHash .\Tuba-*.ipa -Algorithm SHA256` against the text file.
3. Open [Sideloadly](https://sideloadly.io/) on Windows. Select your connected iPhone and the IPA, then sign locally with your Apple account. Follow the prompts on your phone. Use the same account and bundle ID when updating to retain app data.
4. Free signing expires after seven days. Configure automatic refresh or re-sign the app before expiry.

## First session

Search by phrase or paste a watch, Shorts or youtu.be link into Search. Links can include a starting time. Tap a thumbnail to play, then swipe down on the watch sheet to continue browsing. Long-press a card to queue it or follow its channel. Create playlists in Library before adding videos to them.

The player menu includes speed, audio-only playback, repeat, autoplay, sleep timer and a resolution limit for adaptive playback. AVKit provides full screen, captions when available, AirPlay and Picture in Picture on compatible sources. For playback problems try **Settings → Play Apple test stream**. When a native stream is unavailable, tap **Web player** for a temporary, signed-out YouTube session inside Tuba. The website controls ads, playback and background behavior in this mode. If the sample works but YouTube fails, report the source type, app build, iOS version and an example public link. Never include temporary media URLs or credentials.

## Feature coverage

| Area | Behavior |
| --- | --- |
| Home and Search | Public results, topical searches, local Continue Watching, channel pages and pagination. A public search supplies the default feed when YouTube returns an empty signed-out home page. |
| Following and Library | Device-only follows, likes, queue, playlists, Watch Later, watch and search history, progress, JSON export. |
| Playback | AVPlayer with lock-screen media controls, background audio, wired and wireless routes, playback queue and retry. Screen locking and external devices require physical testing. |
| Ads | Excludes labeled promotions from native feeds and plays selected program media without scheduling separate ad entries. Ads embedded in a stream may still play. |
| Creator sponsorships | Optional SponsorBlock integration in Settings. Only sponsor ranges are skipped. Use Undo to replay the last skipped range. |
| Shorts, chapters and comments | Vertical paging and read-only metadata where the public service returns supported formats. |
| Account and creator tools | No Google sign-in, cross-device sync, posting, purchases, downloads, Cast or uploader. Use Open in YouTube for unsupported flows. |

## Privacy and service limits

The app connects directly to YouTube and its media hosts using an unofficial integration. The [YouTubeKit dependency](https://github.com/alexeichhorn/YouTubeKit) is pinned and configured for local operation. There is no Tuba server, analytics SDK or shared API key. The Apple test stream contacts Apple. When enabled, SponsorBlock sends the first four hexadecimal characters of a video ID hash to sponsor.ajay.app. Pausing history also turns off SponsorBlock lookups. Exports contain local viewing history, saved videos and searches.

YouTube [says that blocking ads violates its terms](https://support.google.com/youtube/answer/14129599?hl=en) and can restrict playback. The in-app web player opens the mobile YouTube site using temporary WebKit storage. Public feeds, stream availability and format support can change independently of the app. Tuba cannot guarantee ad-free playback or feature parity with the first-party app.

## Build and test

GitHub Actions selects Xcode 26.6 on macos-26 and XcodeGen 2.44.1. The project specification pins the YouTubeKit revision. The workflow runs on main pushes, version tags, manual dispatch and pull requests. Pull requests perform compilation and deterministic tests only. No signing keys are required by CI.

On a Mac with those tools, run `bash scripts/build.sh` in a clean checkout, then `bash scripts/test.sh`. The first script generates the icon and project, builds Release for the iPhoneOS SDK and checks the archive layout, arm64 executable, platform, minimum version and background mode. The second runs unit and UI tests on an installed iOS 26 simulator. Run `bash scripts/test.sh service` after the simulator suite for optional live checks. Service failures are reported separately because availability varies by region and network.

Before relying on a build for daily listening, run the [device checklist](Tuba-Plan.md) on Wi-Fi and cellular. Check a long video with the phone locked, transitions across queued items, Bluetooth disconnect, a phone call, returning from Picture in Picture, and reinstalling over the previous build. Record startup delays and any ads separately. A simulator build alone cannot establish these outcomes.
