# Tuba

A SwiftUI video client for iOS 26 and later. The player runs signed out. Tuba keeps its library on the device and uses one native player across the watch screen and mini-player.

## Install from Windows

1. Open [Tuba iOS builds](https://github.com/pdmIV/Tuba/actions/workflows/ios.yml) while signed in to GitHub. Open a successful build on main.
2. Download the **Tuba-iOS** artifact and extract the ZIP. It contains an unsigned IPA and SHA256.txt. In PowerShell, compare `Get-FileHash .\Tuba-*.ipa -Algorithm SHA256` against the text file.
3. Open [Sideloadly](https://sideloadly.io/) on Windows. Select your connected iPhone and the IPA, then sign locally with your Apple account. Follow the prompts on your phone. Use the same account and bundle ID when updating to retain app data.
4. Free signing expires after seven days. Configure automatic refresh or re-sign the app before expiry.

## First session

Search by phrase or paste a watch, Shorts or youtu.be link into Search. Links can include a starting time. Tap a thumbnail to play. Swipe down on the picture or tap the down arrow to keep listening in the mini-player. Tap the picture once for controls. Double-tap the left side to rewind or the center or right side to advance ten seconds. Hold the right side for 2× playback and release to restore your previous speed.

Tap the title for the full description and chapters when available. **Save** toggles Watch Later. Hold **Save** to choose or create a local playlist. **More** includes queue actions, the web player, a timestamped YouTube link and Close player. The queue count appears when you add the first video. Autoplay sits beside Up next.

Tap the gear for playback speed, audio only, repeat, sleep timer, available captions and a resolution limit on adaptive streams. Expand Details to see the format. Full screen keeps the same controls. AirPlay and Picture in Picture use system controls on compatible devices and streams. For playback problems try **Settings → Play Apple test stream**. When a native stream is unavailable, tap **Web player** for a temporary, signed-out YouTube session inside Tuba. The website controls ads, playback and background behavior in this mode. If the sample works but YouTube fails, report the source type, app build, iOS version and an example public link. Never include temporary media URLs or credentials.

## Feature coverage

| Area | Behavior |
| --- | --- |
| Home and Search | Public results, topical searches, local Continue Watching, channel pages and pagination. A public search supplies the default feed when YouTube returns an empty signed-out home page. |
| Following and Library | Device-only follows, likes, queue, playlists, Watch Later, watch and search history, progress, JSON export. |
| Playback | AVPlayer with lock-screen media controls, background audio, wired and wireless routes, playback queue and retry. Screen locking and external devices require physical testing. |
| Ads | Excludes labeled promotions from native feeds and plays selected program media without scheduling separate ad entries. Ads embedded in a stream may still play. |
| Creator sponsorships | Optional SponsorBlock integration in Settings. Only sponsor ranges are skipped. Use Undo to replay the last skipped range. |
| Shorts, chapters and comments | Vertical paging, timestamped chapters, expandable discussion threads and replies on regular videos and Shorts. |
| YouTube account | Sign in to personalize Home and Shorts, like or unlike videos, subscribe or unsubscribe, post comments and reply to threads. |
| Other tools | Full library sync, purchases, downloads, Google Cast and uploading are unavailable. |

## Controls and appearance

In Settings, open Colors for separate accent and progress colors. Turning off Show Continue Watching hides the shelf without clearing watch history or saved positions.

On regular videos, double-tap the center or right for ten seconds forward and the left third to go back. Hold the right half while playing to temporarily play at 2×. Lift your finger to restore the prior speed. Shorts fill the screen and loop. Swipe up or down to switch, tap to pause, and use the framing button to see the uncropped picture.

## Connect a YouTube account

1. Install the IPA, open **Settings → YouTube account** and copy the installed bundle ID. A signing tool may change it.
2. In your Google Cloud project, enable [YouTube Data API v3](https://console.cloud.google.com/apis/library/youtube.googleapis.com). Configure [Google Auth Platform](https://console.cloud.google.com/auth/overview), open **Data Access**, add `https://www.googleapis.com/auth/youtube.force-ssl` and include yourself as a test user if in testing.
3. Create an **iOS** OAuth client in [Clients](https://console.cloud.google.com/auth/clients). Use the bundle ID that Tuba displayed. Leave App Store ID and Team ID empty, and leave Firebase App Check and AI-powered agent unchecked. Paste only the public client ID ending in `.apps.googleusercontent.com` into Settings. There is no client secret to enter or rebuild required.
4. Tap **Sign in with Google**. If you already signed in with read-only access, tap **Enable YouTube actions**. Confirm the account in Apple's authentication session. Open the account view from Settings or Library. Disconnect removes the local token and requests Google revocation. You can also manage [your Google permissions](https://myaccount.google.com/connections).

Tuba requests `youtube.force-ssl` via authorization code with PKCE. Refresh tokens live in the device Keychain. Access tokens stay in memory and only go to Google's APIs. Playback uses public streams. Google testing mode can require renewed sign-in.

## Personalized views and history

- Home and Shorts default to **For You** after sign-in. Tuba mixes recent uploads from subscribed channels and creators of liked videos, prioritizing unwatched items. **Explore** returns to the public catalog. The YouTube shortcut opens the official feed in the YouTube app or browser using that app’s own login. Check that the same YouTube channel is active.
- The Data API does not expose the official Home ranking, Shorts ranking or watch history. **Library → YouTube history** links to live history. For a searchable snapshot, select YouTube and YouTube Music in [Google Takeout](https://takeout.google.com/), select just History in JSON format, unzip it, and import `history/watch-history.json`. Choose the matching account’s export. Tuba cannot verify which account produced that file.
- Imports keep the most recent watch of each video with a recognized link. They are stored separately on this device and excluded from library exports. Replacing the snapshot, disconnecting or granting access again removes the previous snapshot. Local videos you play or save can still appear in a library export.
- **New** means unwatched according to Tuba’s local history and any imported snapshot. Pausing history hides badges. Publication ages appear where the source provides a date. Choose **Settings → Theme → OLED Black** for black backgrounds.
- Comments use the public page when signed out. Reply availability depends on the page. When signed in, Tuba requests threads and replies on demand. Tap **Post** to publish under the connected YouTube identity. Subscribe and Like on the player update that account. Signed-out likes, local follows and local playlists remain separate.

The official [YouTube API policies](https://developers.google.com/youtube/terms/developer-policies) restrict ad blocking and background playback in API clients. Separating account data from playback does not grant a policy exception or guarantee that Google will approve the app.

## Privacy and service limits

The app connects directly to YouTube and its media hosts using an unofficial integration. The [YouTubeKit dependency](https://github.com/alexeichhorn/YouTubeKit) is pinned and configured for local operation. There is no Tuba server, analytics SDK or shared API key. The Apple test stream contacts Apple. When enabled, SponsorBlock sends the first four hexadecimal characters of a video ID hash to sponsor.ajay.app. Pausing history also turns off SponsorBlock lookups. Exports contain local viewing history, saved videos and searches.

YouTube [says that blocking ads violates its terms](https://support.google.com/youtube/answer/14129599?hl=en) and can restrict playback. The in-app web player opens the mobile YouTube site using temporary WebKit storage. Public feeds, stream availability and format support can change independently of the app. Tuba cannot guarantee ad-free playback or feature parity with the first-party app.

## Build and test

GitHub Actions selects Xcode 26.6 on macos-26 and XcodeGen 2.44.1. The project specification pins the YouTubeKit revision. The workflow runs on main pushes, version tags, manual dispatch and pull requests. Pull requests perform compilation and deterministic tests only. No signing keys are required by CI.

On a Mac with those tools, run `bash scripts/build.sh` in a clean checkout, then `bash scripts/test.sh`. The first script generates the icon and project, builds Release for the iPhoneOS SDK and checks the archive layout, arm64 executable, platform, minimum version and background mode. The second runs unit and UI tests on an installed iOS 26 simulator. Run `bash scripts/test.sh service` after the simulator suite for optional live checks. Service failures are reported separately because availability varies by region and network.

Before relying on a build for daily listening, run the [device checklist](Tuba-Plan.md) on Wi-Fi and cellular. Check a long video with the phone locked, transitions across queued items, Bluetooth disconnect, a phone call, returning from Picture in Picture, and reinstalling over the previous build. Record startup delays and any ads separately. A simulator build alone cannot establish these outcomes.
