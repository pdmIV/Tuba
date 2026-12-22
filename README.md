# ![Tuba — YouTube you control](docs/tuba-banner.png)

A SwiftUI video client for iOS 26 and later. The player runs signed out. Tuba keeps its library on the device and uses one native player across the watch screen and mini-player.

## Install from Windows

1. Open [Tuba iOS builds](https://github.com/pdmIV/Tuba/actions/workflows/ios.yml) while signed in to GitHub. Open a successful build on main.
2. Download the **Tuba-iOS** artifact and extract the ZIP. It contains an unsigned IPA and SHA256.txt. In PowerShell, compare `Get-FileHash .\Tuba-*.ipa -Algorithm SHA256` against the text file.
3. Open [Sideloadly](https://sideloadly.io/) on Windows. Select your connected iPhone and the IPA, then sign locally with your Apple account. Follow the prompts on your phone. Use the same account and bundle ID when updating to retain app data.
4. Free signing expires after seven days. Configure automatic refresh or re-sign the app before expiry.

## First session

Tap Search at the top of Home to search or paste a watch, Shorts or youtu.be link. Scroll down to hide the header and up to restore it. Links can include a starting time. Tap a thumbnail to play. Swipe down on the picture or tap the down arrow to keep listening in the mini-player. Tap the picture once for controls. Double-tap the left side to rewind or the center or right side to advance ten seconds. Hold the right side for 2× playback and release to restore your previous speed.

Tap the timeline or drag across it to seek. While dragging, Tuba shows the target time and a frame preview when the stream supports image extraction. A lighter track shows the buffered ranges, and the player shows a spinner when it needs to buffer after a seek.

Tap the title for the full description and chapters when available. **Save** toggles Watch Later. Hold **Save** to choose or create a local playlist. **More** includes queue actions, downloads, the web player, a timestamped YouTube link and Close player. The queue count appears when you add the first video. Autoplay sits beside Up next. If YouTube's suggestions are empty, Tuba looks for more uploads from the creator, then searches using the video and creator names.

Tap the gear for playback speed, audio only, repeat, sleep timer, available captions and a resolution limit on adaptive streams. Expand Details to see the format. Full screen keeps the same controls. AirPlay and Picture in Picture use system controls on compatible devices and streams. For playback problems try **Settings → Play Apple test stream**. When a native stream is unavailable, tap **Web player** for a temporary, signed-out YouTube session inside Tuba. The website controls ads, playback and background behavior in this mode. If the sample works but YouTube fails, report the source type, app build, iOS version and an example public link. Never include temporary media URLs or credentials.

## Feature coverage

| Area | Behavior |
| --- | --- |
| Home and Search | Public results, topical searches, inline video previews, Continue Watching for regular videos, channel pages and pagination. A public search supplies the default feed when YouTube returns an empty signed-out home page. |
| Music and Library | Personalized Quick Picks, Radio and Discover mixes in Music. Library contains Following, Downloads, the connected channel, queue, playlists, Watch Later and watch history. |
| Playback | AVPlayer with lock-screen media controls, background audio, wired and wireless routes, playback queue and retry. **Home → Live** lists broadcasts; the **Live** control returns a compatible HLS stream to its live edge. |
| Ads | Excludes labeled promotions from native feeds and plays selected program media without scheduling separate ad entries. Ads embedded in a stream may still play. |
| Creator sponsorships | Optional SponsorBlock integration in Settings. Only sponsor ranges are skipped. Use Undo to replay the last skipped range. |
| Shorts, chapters and comments | Recent Shorts, vertical paging, timestamped chapters and comments, expandable threads and replies. Under regular videos, the comment preview prefers relevant comments that mention the current playback position. |
| YouTube account | Sign in to personalize Home and Shorts, like or dislike videos, subscribe or unsubscribe, post comments and reply to threads. |
| Offline playback | Use **Download** on a compatible video and play it from **Library → Downloads**. Downloads need a public MP4 with video and audio; adaptive-only streams and livestreams aren't supported. |

## Controls and appearance

Tap Home again while on Home to return to the top. Pull down at the top or pull up past the end for a fresh ranking. Home gives a small boost to recent uploads and varies the order of similarly ranked videos. The current feed stays visible until replacement videos arrive. Pause scrolling to preview a visible video; use its speaker button to turn on sound. Muted previews show captions when the source supplies them.

Choose **Home → Explore** for the Music, Gaming, Technology, News, Podcasts, Sports and Live feeds. Tap an icon tile to open its feed. **For You** keeps your main recommendations and Continue Watching.

In **Music**, Quick Picks rotates across your favorite artists, top tracks and heavy rotation; Radio pairs a seed chip rail (**Your mix** plus your top artists) with related tracks and similar-artist searches; and Discover surfaces unheard tracks adjacent to your taste. Pull down to refresh for a fresh rotation of seeds. With discovery enabled and history active, Music can use learned artists, tracks and genres in YouTube searches.

In Settings, open Colors for separate accent and progress colors. Turning off Show Continue Watching hides the shelf without clearing watch history or saved positions.

Rotating an iPhone to landscape expands regular video playback. Fullscreen uses the display behind the safe areas, preserves the video's aspect ratio and keeps the controls clear of the screen edges. Portrait restores the previous full-screen, watch or mini-player view. Swipe vertically in Shorts to change videos and tap the picture to pause. Tap **Fit video** beside Home to show the full frame with space around it, or use the small back chevron to return to the Shorts gallery.

**Settings → Open Shorts full screen** skips the gallery when you select Shorts. **Preload nearby Shorts** is on by default. Tuba prepares the next two stream sources and player items concurrently and keeps nearby assets for quick backtracking. The cache lives in memory for the session. Preloading uses network data, pauses in Low Power Mode and can be turned off.

## Recommendations

Enable **Settings → Recommendations → FlowNeuro** to use the on-device recommender on Home and Shorts. This private Swift port uses code and model data from the [Flow Android Client](https://github.com/Flow-Tube/Flow), copyright © 2025–2026 Flow | A-EDev, under [GPLv3](Tuba/Flow-License.txt). The [pinned reference](https://github.com/Flow-Tube/Flow/tree/a1e067b06548c23d0bec569b56c79db8705e15f6) and [replay guide](Replay/README.md) describe what has been compared and where results can differ.

**Settings → Your taste** shows your persona, maturity and overall versus current time-of-day traits. Choose interests, boost or block topics, review proposed searches and manage channel memory. **Follow recent interests** uses similarity to recently watched titles across active days. Dislikes use FlowNeuro's negative feedback for videos and Shorts. **Mark as repetitive** pauses a subject for part of a week; undo it in Your taste. The Music tab uses its own artist and listening model, even when Home and Shorts use the public ranking. The text engine includes seven [Snowball](https://snowballstem.org/) stemmers under the [Snowball license](Tuba/Snowball/Snowball-License.txt).

**Discover related videos** defaults off. Enabling it adds learned topics to Explore and lets Tuba send selected topics, video IDs and channel IDs to YouTube on refresh and pagination, and artist, track and genre searches on Music. Pausing history suspends learning and personalized discovery. **Settings → Import watch-history.json** and **Manage profiles** both include **Use existing watch history**. Set how many recent Takeout videos FlowNeuro should use (100–10,000, default 2,000), in addition to local watches. A green checkmark shows a successful run. Changing the limit does not remove what the profile has already learned. Manage profiles can also import, export or reset the video and music profiles independently. Backups contain personal data. Clearing local history or resetting all recommendations removes both profiles and the retained migration copy.

## Transcript Insights

In **Settings → Transcript Insights**, choose **Apple Intelligence** for on-device analysis on an eligible iPhone or iPad, **OpenAI** for the built-in model, or **OpenAI-compatible** for another server. Open a video's title → **Video details → Transcript insights** and tap **Analyze**. Shorts have a transcript button in the action rail. Analysis runs only on request and pauses with history. Tuba requests readable public captions via YouTube's mobile player endpoint (falling back to the watch page when needed), removes overlapping text and samples long transcripts. Remote providers receive caption text. Tuba never uploads video or audio for analysis.

For **OpenAI-compatible**, enter a trusted HTTPS base URL such as `https://example.com/v1` and the server's model ID. Tap **Save endpoint**, then save a separate bearer key if the server requires one. A base URL uses Chat Completions. You can also enter the full URL ending in `/chat/completions` or `/responses`. The model needs to return a JSON object with a `summary` string and a `topics` array of strings. Changing the URL removes the previous server key. Custom servers never receive the built-in OpenAI key and are excluded from its usage meter.

With **FlowNeuro** on, up to six topics from the selected provider supplement the title, description and publisher tags when Tuba learns from an interaction on Home or Shorts. Analyzing a video alone never counts as feedback. If the result arrives after a watch, like or save, it can add missing topics to the most recent such interaction for up to five minutes. The separate music listening model is unchanged. Switching providers or choosing **Off** stops using the previous provider's cached topics for new interactions. Previously learned interests remain in the profile and can inform searches if **Discover related videos** is enabled. Clearing history removes the local summaries and resets the profiles.

The OpenAI option sends the caption text to OpenAI using **GPT‑6 Luna**. The key is stored in the device-only Keychain. Tuba estimates dollar spend from the API’s reported input and output tokens and [standard prices](https://developers.openai.com/api/docs/models/gpt-6-luna). Enter your starting API credit to see estimated spend and remaining credit. The meter covers this device’s Tuba requests; it doesn’t query or limit your OpenAI balance. You can clear usage or reset starting credit separately.

## Connect a YouTube account

1. Install the IPA, open **Settings → YouTube account** and copy the installed bundle ID. A signing tool may change it.
2. In your Google Cloud project, enable [YouTube Data API v3](https://console.cloud.google.com/apis/library/youtube.googleapis.com). Configure [Google Auth Platform](https://console.cloud.google.com/auth/overview), open **Data Access**, add `https://www.googleapis.com/auth/youtube.force-ssl` and include yourself as a test user if in testing.
3. Create an **iOS** OAuth client in [Clients](https://console.cloud.google.com/auth/clients). Use the bundle ID that Tuba displayed. Leave App Store ID and Team ID empty, and leave Firebase App Check and AI-powered agent unchecked. Paste only the public client ID ending in `.apps.googleusercontent.com` into Settings. There is no client secret to enter or rebuild required.
4. Tap **Sign in with Google**. If you already signed in with read-only access, tap **Enable YouTube actions**. Confirm the account in Apple's authentication session. Open the account view from Settings or Library. Disconnect removes the local token and requests Google revocation. You can also manage [your Google permissions](https://myaccount.google.com/connections).

Tuba requests `youtube.force-ssl` via authorization code with PKCE. The public OAuth client ID is saved to iCloud Keychain when sync is enabled. Refresh tokens live in the device-only Keychain. Access tokens stay in memory and only go to Google's APIs. Playback uses public streams. Google testing mode can require renewed sign-in.

## Connect Spotify for Music tastes

1. Open the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard) with a Spotify Premium account and create an app.
2. Under **Redirect URIs**, add **`tuba-spotify://callback`** exactly (no trailing slash). Enable **Web API** if shown, save the app, then copy only the 32-character **Client ID** from its settings (never paste your Client Secret).
3. In Tuba, open **Settings → Spotify taste**, paste the Client ID, tap **Sign in with Spotify**, and turn on **Use taste profile in Music searches**.

Tuba uses Authorization Code with PKCE and requests `user-top-read`, `user-read-recently-played`, `user-library-read` and `user-follow-read`. It syncs your short/medium/long top artists, top tracks, recent plays (cursor-tracked to avoid double-counting), up to 200 followed artists and up to 150 newest saved tracks into the on-device `FlowMusic` profile. Refresh tokens stay in the device-only Keychain; Spotify Personal-tier refresh tokens expire after 180 days, after which you can sign in again.

You can also import Spotify data files without connecting the API: request **Extended streaming history** at [spotify.com/account/privacy](https://www.spotify.com/account/privacy/), then choose **Import Streaming_History_Audio JSON** on the same screen. Multi-select `Streaming_History_Audio_*.json` files (or standard `StreamingHistory_music_*.json`). Plays shorter than 30 seconds and non-music entries are ignored, and all imported history stays on the device.

## Personalized views and history

- Home and Shorts default to **For You** after sign-in. Tuba mixes recent uploads from subscribed channels and creators of liked videos, excluding videos recognized in local or imported history. This applies to FlowNeuro discovery and public fallback suggestions too. Continue Watching is a separate shelf for resuming unfinished videos. **Explore** returns to the public catalog.
- The Data API does not expose the official Home ranking, Shorts ranking or watch history. For a searchable snapshot, select YouTube and YouTube Music in [Google Takeout](https://takeout.google.com/), select just History in JSON format, unzip it, and open **Settings → Import watch-history.json** to select `history/watch-history.json`. Choose the matching account’s export. Tuba cannot verify which account produced that file. You can also open the import screen from **Library → YouTube history**.
- **Library → History** combines Tuba's history and the imported snapshot, with separate filters for Videos and Shorts. Imports keep the most recent dated watch for each recognized video ID; entries identified by a Shorts URL are marked as Shorts. The latest raw `watch-history.json` is saved per connected YouTube channel and restored on launch. A build signed with Tuba's iCloud Documents capability can sync automatically. With other signing profiles, use **YouTube history → Choose iCloud Drive folder** once to let Tuba save and restore the snapshot through Files. Previously imported snapshots from older builds need to be reimported once to sync the raw JSON. Takeout files stay out of library exports.
- **New** means unwatched according to Tuba’s local history and any imported snapshot. Pausing history hides badges. Publication ages appear where the source provides a date. Choose **Settings → Theme → OLED Black** for black backgrounds.
- Comments use the public page when signed out. Tap a timestamp to seek, or tap the top-comment preview to open its thread. Sort by relevance, likes among loaded comments, or recency. Counts that YouTube doesn't provide, including public dislike totals, are shown as unavailable. When signed in, **Post**, **Subscribe** and video ratings update the connected account.
- Channel pages show the full banner and creator-curated Featured sections. Switch to Uploads, Recommended or Livestreams. Recommended ranks the channel’s uploads with your FlowNeuro profile when enabled. **Library → My channel** opens the connected account’s channel.
- Tuba filters members-only badges from public feeds. Playback uses signed-out streams, so paid memberships cannot unlock those videos in Tuba.

The official [YouTube API policies](https://developers.google.com/youtube/terms/developer-policies) restrict ad blocking and background playback in API clients. Separating account data from playback does not grant a policy exception or guarantee that Google will approve the app.

## Privacy and service limits

The app connects directly to YouTube and its media hosts using an unofficial integration. The [YouTubeKit dependency](https://github.com/alexeichhorn/YouTubeKit) is pinned and configured for local operation. There is no Tuba server, analytics SDK or shared API key. The Apple test stream contacts Apple. Optional Spotify sync connects directly to Spotify using your own Client ID and keeps tokens in the device-only Keychain. When enabled, SponsorBlock sends the first four hexadecimal characters of a video ID hash to sponsor.ajay.app. Pausing history also turns off SponsorBlock lookups. Exports contain local viewing history, saved videos and searches.

YouTube [says that blocking ads violates its terms](https://support.google.com/youtube/answer/14129599?hl=en) and can restrict playback. The in-app web player opens the mobile YouTube site using temporary WebKit storage. Public feeds, stream availability and format support can change independently of the app. Tuba cannot guarantee ad-free playback or feature parity with the first-party app.

## Build and test

GitHub Actions selects Xcode 26.6 on macos-26 and XcodeGen 2.44.1. The project specification pins the YouTubeKit revision. The workflow runs on main pushes, version tags, manual dispatch and pull requests. Pull requests perform compilation and deterministic tests only. No signing keys are required by CI.

On a Mac with those tools, run `bash scripts/build.sh` in a clean checkout, then `bash scripts/test.sh`. The first script generates the project using the checked-in app icon, builds Release for the iPhoneOS SDK and checks the archive layout, arm64 executable, platform, minimum version and background mode. The second runs unit and UI tests on an installed iOS 26 simulator. Run `bash scripts/test.sh service` after the simulator suite for optional live checks. Service failures are reported separately because availability varies by region and network.

Before relying on a build for daily listening, run the [device checklist](Tuba-Plan.md) on Wi-Fi and cellular. Check a long video with the phone locked, transitions across queued items, Bluetooth disconnect, a phone call, returning from Picture in Picture, and reinstalling over the previous build. Record startup delays and any ads separately. A simulator build alone cannot establish these outcomes.
