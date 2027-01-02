# Tuba

![Tuba — YouTube you control](docs/tuba-banner.png)

[![License GPL-3.0-only](https://img.shields.io/badge/license-GPL--3.0--only-blue.svg)](LICENSE)

**[Documentation](https://peter-mora-iv.gitbook.io/tuba/)**

A SwiftUI video client for iOS 26 and later. The player runs signed out. Tuba keeps its library on the device and uses one native player across the watch screen and mini-player.

## Install on iPhone

### Option A: BariStore + LiveContainer (recommended — no computer)

1. Install **a-Shell** (or **a-Shell mini**) and **Clash Mi** from the App Store.
2. In Clash Mi, import the loopback profile: `https://barismd.github.io/BariStore/loopback.yaml` and turn the VPN on.
3. Open a-Shell and run `curl -fsSL https://barismd.github.io/BariStore/install.sh | sh`, then type `baristore` to complete setup with your Apple Account.
4. Open [Tuba iOS builds](https://github.com/pdmIV/Tuba/actions/workflows/ios.yml) while signed in to GitHub, download the **Tuba-iOS** artifact ZIP from a successful `main` build, and extract the unsigned `.ipa`.
5. Install **LiveContainer** via BariStore, then send the Tuba `.ipa` straight into LiveContainer to bypass the free Apple ID 3-app limit. Refresh signed apps with `baristore refresh` before the 7-day expiry.

A full visual, interactive walkthrough (including BariStore, LiveContainer, Google/Spotify/OpenAI API setup, and app button maps) is available in the [interactive setup guide](https://pdmiv.github.io/tuba/).

### Option B: Sideloadly (Windows)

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
| Home and Search | Public results, topical searches, inline video previews, Continue Watching for regular videos, channel pages and automatic bottom pagination. A public search supplies the default feed when YouTube returns an empty signed-out home page. |
| Music and Library | Personalized Quick Picks, Radio and Discover mixes with auto-pagination, song deduplication and artist diversification. Library contains Liked (synced with YouTube when signed in), Following, Downloads, the connected channel, queue, playlists, Watch Later and watch history. |
| Playback | AVPlayer with lock-screen media controls, background audio, wired and wireless routes, playback queue and retry. **Home → Live** lists broadcasts; the **Live** control returns a compatible HLS stream to its live edge. |
| Ads | Excludes labeled promotions from native feeds and plays selected program media without scheduling separate ad entries. Ads embedded in a stream may still play. |
| Creator sponsorships | Optional SponsorBlock integration in Settings. Only sponsor ranges are skipped. Use Undo to replay the last skipped range. |
| Shorts, chapters and comments | Recent Shorts, vertical paging, timestamped chapters and comments (including animated GIF and image attachments), expandable threads and replies. During playback, Tuba loads up to five pages of comments in the background, or two on expensive connections. Attachments load with visible rows. The preview uses written timestamps and available playback offsets, with a preference for close, popular matches. |
| YouTube account | Sign in to personalize Home and Shorts, view synced Liked videos, like or dislike videos, subscribe or unsubscribe, post comments and reply to threads. |
| Tuba Cloud | Optional Google Drive `appDataFolder` sync using your connected YouTube account — preferences, library, encrypted history, encrypted FlowNeuro profiles and optional encrypted API keys/Spotify credentials. |
| Offline playback | Use **Download** on a compatible video and play it from **Library → Downloads**. Downloads need a public MP4 with video and audio; adaptive-only streams and livestreams aren't supported. |

## Controls and appearance

Tap Home again while on Home to return to the top. Pull down at the top or pull up past the end for a fresh ranking — refresh scans past already-shown channels on **For You** and fetches continuations when needed on **Explore** or signed-out Home. Home automatically loads more videos as you approach the bottom. Local ranking gives a small boost to recent uploads and varies the order of similarly ranked videos. The current feed stays visible until replacement videos arrive. Pause scrolling to preview a visible video; use its speaker button to turn on sound. Muted previews show captions when the source supplies them.

Home, the Shorts gallery and Music count a card as seen after at least 60% stays visible for 0.6 seconds while the app is active. Music counts repeat impressions at most once per track every 30 minutes. These impressions affect future mixes without adding plays. Pausing history stops tracking.

Choose **Home → Explore** for the Music, Gaming, Technology, News, Podcasts, Sports and Live feeds. Tap an icon tile to open its feed. **For You** keeps your main recommendations and Continue Watching.

In **Music**, Quick Picks rotates across your favorite artists, top tracks and heavy rotation; Radio starts from up to three distinct songs by your top artists (**Your mix**) or an artist you select and favors tracks and artists that YouTube recommends for multiple songs; and Discover surfaces unheard tracks adjacent to your taste. Music automatically loads more tracks as you scroll to the bottom, collapses duplicate uploads of the same song (keeping remixes, live, acoustic and other variants separate while preferring official `- Topic`, `VEVO` and artist uploads over lyric reuploads), and spreads repeated artists across each mix. Pull down to refresh for a fresh rotation of seeds. With discovery enabled and history active, Music can use learned artists, tracks, related artists and genres in YouTube searches.

In Settings, open Colors for separate accent and progress colors. Turning off Show Continue Watching hides the shelf without clearing watch history or saved positions.

Rotating an iPhone to landscape expands regular video playback. Fullscreen uses the display behind the safe areas, preserves the video's aspect ratio and keeps the controls clear of the screen edges. Portrait restores the previous full-screen, watch or mini-player view. Fullscreen Shorts show the system time in the upper-right corner. Swipe vertically in Shorts to change videos and tap the picture to pause. Tap **Fit video** beside Home to show the full frame with space around it, or use the small back chevron to return to the Shorts gallery.

**Settings → Open Shorts full screen** skips the gallery when you select Shorts. **Preload nearby Shorts** is on by default. Tuba prepares the next two stream sources and player items concurrently and keeps nearby assets for quick backtracking. The cache lives in memory for the session. Preloading uses network data, pauses in Low Power Mode and can be turned off.

## Recommendations

Enable **Settings → Recommendations → FlowNeuro** to use the on-device recommender on Home and Shorts. This private Swift port uses code and model data from the [Flow Android Client](https://github.com/Flow-Tube/Flow), copyright © 2025–2026 Flow | A-EDev, under [GPLv3](Tuba/Flow-License.txt). The [pinned reference](https://github.com/Flow-Tube/Flow/tree/a1e067b06548c23d0bec569b56c79db8705e15f6) and [replay guide](Replay/README.md) describe what has been compared and where results can differ.

**Settings → Your taste → Taste badges** shows the next milestone and 18 medals across six titles. Boost topics, explore channels, or build your video, Shorts and music profiles. Pin any earned title to Your taste. Medals reflect the current profiles, so editing or resetting them can change your collection. Pinning a title leaves recommendations unchanged.

**Settings → Your taste** shows your persona, maturity and overall versus current time-of-day traits. Choose interests, boost or block topics, review proposed searches and manage channel memory. **Follow recent interests** uses similarity to recently watched titles across active days. Dislikes use FlowNeuro's negative feedback for videos and Shorts. **Mark as repetitive** pauses a subject for part of a week; undo it in Your taste. On Home, an additional on-device quality layer (`HomeQuality`) layers multi-seed `.related(id)` consensus (seeded from Watch Later, Liked and recent non-music regular videos, never mixing music into Home), view velocity and channel-relative breakout scoring, stale-query tracking, a per-lane satisfaction and per-channel CTR/regret model, and a 90-minute within-session mood boost on top of FlowNeuro. The Music tab uses its own artist and listening model — with YouTube-derived related artists, soft skip and impression rotation on Radio/Discover, multi-genre extraction from tags and titles, `- Topic` artist reconciliation, and an interactive **Discovery appetite** (`Familiar` ↔ `Adventurous`) slider in **Music taste** — even when Home and Shorts use the public ranking. Discovery freshness queries use dynamic calendar years. The text engine includes seven [Snowball](https://snowballstem.org/) stemmers under the [Snowball license](Tuba/Snowball/Snowball-License.txt).

**Discover related videos** defaults off. Enabling it adds learned topics to Explore and lets Tuba send selected topics, video IDs and channel IDs to YouTube on refresh and pagination, and artist, track and genre searches on Music. Pausing history suspends learning and personalized discovery. **Settings → Import watch-history.json** and **Manage profiles** both include **Use existing watch history**. Set how many recent Takeout videos FlowNeuro should use (100–10,000, default 2,000), in addition to local watches. A green checkmark shows a successful run. Changing the limit does not remove what the profile has already learned. Manage profiles can also import, export or reset the video and music profiles independently. Backups contain personal data. Clearing local history or resetting all recommendations removes both profiles and the retained migration copy.

## AI Integration

In **Settings → AI Integration**, choose **Apple Intelligence** for on-device analysis on an eligible iPhone or iPad, **OpenAI** for the built-in model, or **OpenAI-compatible** for another server. Open a video's title → **Video details → Transcript insights** and tap **Analyze**. Saved summaries identify their provider. **Test Apple Intelligence** in settings runs a built-in sample on your device without fetching captions or using an API key. Apple Intelligence condenses the captions in order, then combines the notes into a summary and topics. It processes up to 16 sections, using the model’s token budget on iOS 26.4 and later. For longer videos it samples sections across the transcript and labels the result. Sensitive material may still trigger a refusal. Tuba keeps Apple analysis on device and never switches providers automatically. Analysis runs only on request and pauses with history. Tuba requests readable public captions via YouTube's mobile player endpoint (falling back to the watch page when needed) and removes overlapping text. Remote providers receive caption text, sampled for long transcripts. Tuba never uploads video or audio for analysis.

The same provider handles **Generate chapters** in Video details for videos without chapters. Tuba uses timed captions to add chapter titles and breaks to the seek bar. Both features run on request and pause when history is paused.

For **OpenAI-compatible**, enter a trusted HTTPS base URL such as `https://example.com/v1` and the server's model ID. Tap **Save endpoint**, then save a separate bearer key if the server requires one. A base URL uses Chat Completions. You can also enter the full URL ending in `/chat/completions` or `/responses`. The model needs to return a JSON object with a `summary` string and a `topics` array of strings. Forgetting a server keeps its key under **Other saved server keys** until you delete it. Custom servers never receive the built-in OpenAI key and are excluded from its usage meter.

With **FlowNeuro** on, up to six topics from the selected provider supplement the title, description and publisher tags when Tuba learns from an interaction on Home or Shorts. Analyzing a video alone never counts as feedback. If the result arrives after a watch, like or save, it can add missing topics to the most recent such interaction for up to five minutes. The separate music listening model is unchanged. Switching providers or choosing **Off** stops using the previous provider's cached topics for new interactions. Previously learned interests remain in the profile and can inform searches if **Discover related videos** is enabled. Clearing history removes the local summaries and resets the profiles.

The OpenAI option sends the caption text to OpenAI using **GPT‑6 Luna**. Tuba estimates dollar spend from the API’s reported input and output tokens and [standard prices](https://developers.openai.com/api/docs/models/gpt-6-luna). Enter your starting API credit to see estimated spend and remaining credit. The meter covers this device’s Tuba requests; it doesn’t query or limit your OpenAI balance. You can clear usage or reset starting credit separately.

### Recover or delete API keys

New keys are saved in the device-only Keychain. To make a key available after reinstalling, enable iCloud Keychain in iOS Settings and choose **Move to iCloud Keychain** under its provider in **AI Integration**. After reinstalling with the same Apple Account and signing identity, select the provider again. For custom servers, choose **Use saved server URL**, enter the model ID and save the endpoint. Recovery depends on successful sync and continued access to the same Keychain group. **Delete API key** removes the local and synced copies, including on other synced devices. Revoke the key separately at the provider if needed.

## Connect a YouTube account

1. Install the IPA, open **Settings → YouTube account** and copy the installed bundle ID. A signing tool may change it.
2. In your Google Cloud project, enable [YouTube Data API v3](https://console.cloud.google.com/apis/library/youtube.googleapis.com). Configure [Google Auth Platform](https://console.cloud.google.com/auth/overview), open **Data Access**, add `https://www.googleapis.com/auth/youtube.force-ssl` and include yourself as a test user if in testing.
3. Create an **iOS** OAuth client in [Clients](https://console.cloud.google.com/auth/clients). Use the bundle ID that Tuba displayed. Leave App Store ID and Team ID empty, and leave Firebase App Check and AI-powered agent unchecked. Paste only the public client ID ending in `.apps.googleusercontent.com` into Settings. There is no client secret to enter or rebuild required.
4. Tap **Sign in with Google**. If you already signed in with read-only access, tap **Enable YouTube actions**. Confirm the account in Apple's authentication session. Open the account view from Settings or Library. Disconnect removes the local token and requests Google revocation. You can also manage [your Google permissions](https://myaccount.google.com/connections).

Tuba requests `youtube.force-ssl` via authorization code with PKCE. The public OAuth client ID is saved to iCloud Keychain when sync is enabled. Refresh tokens live in the device-only Keychain. Access tokens stay in memory and only go to Google's APIs. Playback uses public streams. Google testing mode can require renewed sign-in.

## Tuba Cloud

Open **Settings → Tuba Cloud** after signing in to your YouTube account to back up and synchronize Tuba across reinstalls and devices using your own Google Drive's hidden application-data folder (`drive.appdata`). There is no separate Tuba Cloud account, backend server, or paid database.

1. In your existing Google Cloud project, enable **Google Drive API** (`drive.googleapis.com`) and add `https://www.googleapis.com/auth/drive.appdata` under **Google Auth Platform → Data Access**.
2. Sign in to **Settings → YouTube account** as usual.
3. Open **Settings → Tuba Cloud**, turn on **Enable Tuba Cloud**, and approve the incremental Google Drive prompt. Declining leaves YouTube working normally.
4. Set up your high-entropy recovery key and save it in a password manager or offline location. Tuba never uploads the plaintext recovery key or master encryption key to Google Drive.

| File in `appDataFolder` | Contents | Encryption |
| --- | --- | --- |
| `tuba-manifest.json` | Schema version, file IDs, revisions, hashes, non-secret Google client ID metadata and recovery-key-wrapped master key | Unencrypted metadata |
| `tuba-preferences.json` | Explicit allowlist of appearance, playback, feed, language, AI Integration endpoint and notification rules | Unencrypted |
| `tuba-library.json` | Watch Later, local likes, dislikes, follows, hidden videos and local playlists with record-level tombstones | Unencrypted |
| `tuba-history.enc` | Local watch history, progress positions and recent searches (opt-in) | AES-256-GCM |
| `tuba-flowneuro.enc` | Video, Shorts, Music and HomeQuality personalization profiles plus deduplicated event log | AES-256-GCM |
| `tuba-credentials.enc` | OpenAI key, custom server keys, Spotify Client ID and optional Spotify refresh token (opt-in) | AES-256-GCM |

**Excluded:** Google YouTube/Drive OAuth tokens, downloaded media, thumbnails, caches, temporary transcripts, logs, playback queues and private-mode activity. Spotify Personal-tier refresh tokens rotate on refresh and expire after 180 days; concurrent refreshes on two devices can invalidate one session, in which case Tuba prompts reauthentication.

## Signed-in Home

Choose **Settings → Recommendations → Signed-in Home**. Choose **YouTube** to use your linked account’s recommendations in **For You** on both Home and Shorts. Hybrid and FlowNeuro keep the local Shorts feed. Explore and Music are separate.

| Mode | How videos are selected |
| --- | --- |
| Hybrid (default) | Combines YouTube Home and local ranks, weighting local position 60% and YouTube position 40% before Tuba’s final quality adjustments. |
| YouTube | Keeps YouTube’s order on both feeds and filters watched, hidden, disliked, restricted and promoted items. Home excludes Shorts and recognized music tracks. |
| FlowNeuro | Uses Tuba’s channel and discovery sources without requesting the signed-in web feed. |

For Hybrid or YouTube, sign in under **YouTube account** first. Then choose **Connect YouTube Home** in Recommendations, sign in to the same channel on YouTube’s website, return to YouTube Home and tap **Connect**. This additional step creates an isolated WebKit session on the device. Tuba reads YouTube’s embedded InnerTube Home data and requests further pages in that web session. Tuba does not ask you to copy cookies or send the Data API token to InnerTube. Choose **Disconnect YouTube Home** to clear the web session independently. Disconnecting your YouTube account also clears it.

In YouTube mode, the Shorts gallery and full-screen player use YouTube’s signed-in Shorts sequence. If the sequence is unavailable, Tuba tries Shorts from your linked Home feed before using local suggestions. YouTube can recommend older Shorts. The local 31-day limit and FlowNeuro ranking do not apply to YouTube’s picks. The setting does not change what Tuba reports to YouTube.

This integration is unofficial. YouTube may refuse embedded sign-in or change the feed format. If the session is missing, expired or returns no usable results, Tuba displays a notice and uses FlowNeuro. Pull to refresh to retry. The existing FlowNeuro learning switch remains separate. With it off, signed-in local ranking uses a fresh profile without reading your learned interests. Pausing history disables the signed-in Home feed.

## Connect Spotify for Music tastes

1. Open the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard) with a Spotify Premium account and create an app.
2. Under **Redirect URIs**, add **`tuba-spotify://callback`** exactly (no trailing slash). Enable **Web API** if shown, save the app, then copy only the 32-character **Client ID** from its settings (never paste your Client Secret).
3. In Tuba, open **Settings → Spotify taste**, paste the Client ID, tap **Sign in with Spotify**, and turn on **Use taste profile in Music searches**.

Tuba uses Authorization Code with PKCE and requests `user-top-read`, `user-read-recently-played`, `user-library-read` and `user-follow-read`. It syncs your short/medium/long top artists, top tracks, recent plays (cursor-tracked to avoid double-counting), up to 200 followed artists and up to 150 newest saved tracks into the on-device `FlowMusic` profile. Refresh tokens stay in the device-only Keychain; Spotify Personal-tier refresh tokens expire after 180 days, after which you can sign in again.

You can also import Spotify data files without connecting the API: request **Extended streaming history** at [spotify.com/account/privacy](https://www.spotify.com/account/privacy/), then choose **Import Streaming_History_Audio JSON** on the same screen. Multi-select `Streaming_History_Audio_*.json` files (or standard `StreamingHistory_music_*.json`). Plays shorter than 30 seconds and non-music entries are ignored, and all imported history stays on the device.

## Personalized views and history

- Home and Shorts default to **For You** after sign-in. The local feed mixes recent uploads from subscribed channels and creators of liked videos. Both local and linked recommendations exclude videos recognized in local or imported history. This applies to FlowNeuro discovery and public fallback suggestions too. Continue Watching is a separate shelf for resuming unfinished videos. **Explore** returns to the public catalog.
- The Data API does not expose the official Home ranking, Shorts ranking or watch history. For a searchable snapshot, select YouTube and YouTube Music in [Google Takeout](https://takeout.google.com/), select just History in JSON format, unzip it, and open **Settings → Import watch-history.json** to select `history/watch-history.json`. Choose the matching account’s export. Tuba cannot verify which account produced that file. You can also open the import screen from **Library → YouTube history**.
- **Library → History** combines Tuba's history and the imported snapshot, with separate filters for Videos and Shorts. Imports keep the most recent dated watch for each recognized video ID; entries identified by a Shorts URL are marked as Shorts. The latest raw `watch-history.json` is saved per connected YouTube channel and restored on launch. A build signed with Tuba's iCloud Documents capability can sync automatically. With other signing profiles, use **YouTube history → Choose iCloud Drive folder** once to let Tuba save and restore the snapshot through Files. Previously imported snapshots from older builds need to be reimported once to sync the raw JSON. Takeout files stay out of library exports.
- **New** means unwatched according to Tuba’s local history and any imported snapshot. Pausing history hides badges. Publication ages appear where the source provides a date. Choose **Settings → Theme → OLED Black** for black backgrounds.
- Comments use the public page when signed out. Tap a timestamp to seek, or tap the top-comment preview to open its thread. Sort by relevance, likes among loaded comments, or recency. Counts that YouTube doesn't provide, including public dislike totals, are shown as unavailable. Attached animated GIFs, animated WebP, APNG and still images (including GIF-only comments) play natively from trusted HTTPS Google, YouTube, Tenor and Giphy media hosts with in-memory caching and respect **Reduce Motion**; previews under videos show a compact `GIF / Image` badge. Signed-in YouTube Data API `imageUrl` links are temporary (~6-hour TTL) and refresh automatically when reloading comments. When signed in, **Post**, **Subscribe** and video ratings update the connected account, and **Library → Liked** shows your synced YouTube liked videos (with pull-to-refresh, automatic pagination and immediate updates on like/dislike) alongside any local-only likes.
- Channel pages show the full banner and creator-curated Featured sections. Switch to Uploads, Recommended or Livestreams. Recommended ranks the channel’s uploads with your FlowNeuro profile when enabled. **Library → My channel** opens the connected account’s channel.
- Tuba filters members-only badges from public feeds. Playback uses signed-out streams, so paid memberships cannot unlock those videos in Tuba.

The official [YouTube API policies](https://developers.google.com/youtube/terms/developer-policies) restrict ad blocking and background playback in API clients. Separating account data from playback does not grant a policy exception or guarantee that Google will approve the app.

## Privacy and service limits

The app connects directly to YouTube and its media hosts using an unofficial integration. The [YouTubeKit dependency](https://github.com/alexeichhorn/YouTubeKit) is pinned and configured for local operation. There is no Tuba server, analytics SDK or shared API key. The Apple test stream contacts Apple. Optional Spotify sync connects directly to Spotify using your own Client ID and keeps tokens in the device-only Keychain. On-device recommendation signals (including Home quality, lane satisfaction and session mood) stay local and clear with history. When enabled, SponsorBlock sends the first four hexadecimal characters of a video ID hash to sponsor.ajay.app. Pausing history also turns off SponsorBlock lookups. Exports contain local viewing history, saved videos and searches.

YouTube [says that blocking ads violates its terms](https://support.google.com/youtube/answer/14129599?hl=en) and can restrict playback. The in-app web player opens the mobile YouTube site using temporary WebKit storage. Public feeds, stream availability and format support can change independently of the app. Tuba cannot guarantee ad-free playback or feature parity with the first-party app.

## License

Copyright (c) 2026 Peter D. Mora IV and Tuba contributors.

Tuba is free software. You may redistribute and modify it under the [GNU General Public License version 3 only](LICENSE) (`GPL-3.0-only`). Tuba comes without warranty. See [Third-party notices](THIRD_PARTY_NOTICES.md) for the Flow Android Client, YouTubeKit and Snowball credits and license terms. The app includes offline license texts under **Settings → Diagnostics → Open source licenses**.

### Source for a build

Use the link for your IPA filename in the [nightly release](https://github.com/pdmIV/Tuba/releases/tag/nightly) or the corresponding stable release. The rolling nightly tag can point to a different build. Each new IPA artifact includes `SOURCE.md` with the full commit, source archive, build instructions and pinned dependency. CI builds also link to their revision in Settings.

Push a `v*` tag to start a stable build. Once the device build and unit tests pass, CI prepares a draft release. Review the draft and publish it manually. When distributing an IPA separately, include its `SOURCE.md` and keep the matching source available to recipients.

## Build versions

A nightly uses the highest of the project version and stable version tags reachable from the build commit. CI adds its workflow run number to the patch number. For example, run 87 on the `0.9.0` line produces `0.9.87` (build 87). The IPA, installer feed and **Settings → Diagnostics** use the same version. Retrying a run keeps its build number.

A stable tag such as `v1.0.0` sets the exact version `1.0.0`. Choose a higher minor or major version when moving from a nightly to a stable release so installers recognize it as an upgrade. Local builds keep the version in `project.yml`.

## Build and test

GitHub Actions selects Xcode 26.6 on macos-26 and XcodeGen 2.44.1. The project specification pins the YouTubeKit revision. The workflow runs on main pushes, version tags, manual dispatch and pull requests. Pull requests perform compilation and deterministic tests only. No signing keys are required by CI. Build diagnostics (`.log`, `.dSYM` and `.xcresult` bundles) are uploaded on failure only with 1-day retention, and `Tuba-iOS-*` artifacts use a 30-day fallback expiration. The [Artifact Cleanup workflow](.github/workflows/artifact-cleanup.yml) runs after `Tuba iOS` completes, daily at 06:00 UTC, and on manual dispatch to keep the latest 3 `Tuba-iOS-*` builds and prune any `Diagnostics-*` artifacts older than 24 hours.

On a Mac with those tools, run `bash scripts/build.sh` in a clean checkout, then `bash scripts/test.sh`. The first script generates the project using the checked-in app icon, builds Release for the iPhoneOS SDK and checks the archive layout, arm64 executable, platform, minimum version and background mode. The second runs unit and UI tests on an installed iOS 26 simulator. Run `bash scripts/test.sh service` after the simulator suite for optional live checks. Service failures are reported separately because availability varies by region and network.

Before relying on a build for daily listening, run the [device checklist](Tuba-Plan.md) on Wi-Fi and cellular. Check a long video with the phone locked, transitions across queued items, Bluetooth disconnect, a phone call, returning from Picture in Picture, and reinstalling over the previous build. Record startup delays and any ads separately. A simulator build alone cannot establish these outcomes.
