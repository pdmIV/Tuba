# FlowNeuro reference replay

The baseline for this private Swift port is [Flow Android Client](https://github.com/Flow-Tube/Flow) at [a1e067b06548c23d0bec569b56c79db8705e15f6](https://github.com/Flow-Tube/Flow/tree/a1e067b06548c23d0bec569b56c79db8705e15f6). Copyright (C) 2025–2026 Flow | A-EDev. The [upstream GPLv3 license](../Tuba/Flow-License.txt) accompanies the port.

**Status — partial parity.** A successful replay establishes agreement on the recorded inputs and on the stages listed below. The full Android app, the SwiftUI routes and the two live feeds are outside this comparison.

## Run the committed fixtures

Run from the Tuba repository root. XcodeGen includes [FlowReference.json](../Tests/FlowReference.json) and [FlowHome.json](../Tests/FlowHome.json) in the test bundle and the two generated model resources in the app. The existing test scheme includes [FlowReplayTests](../Tests/FlowReplay.swift). The replay needs neither YouTube nor an account. The normal iOS build still resolves its package dependencies.

On macOS with Xcode 26.6 and XcodeGen 2.44.1, run the existing commands.

```sh
bash scripts/build.sh
bash scripts/test.sh
```

To run only the portable comparison and engine route checks with Swift 6, a C compiler and Python 3, use the following commands in a shell with a configured Swift SDK.

```sh
bash Replay/run.sh
```

The portable script extracts the app's Clip, Feed and age parsing code, omits UI metadata and includes FlowNeuro.swift. It uses the production engine and loads resources from the working tree. A discrepancy exits with a failure. String keys, decisions, packed vectors and ordered IDs must match exactly. Floating point values must be finite and within an absolute tolerance of 1e-8.

## Rebuild the reference

Use a clean checkout of the pinned commit, Python 3, Git and a JDK with java and javac available. This run used JDK 25.0.2, Kotlin 2.2.21 and ICU4J 77.1. On first use the [dependency lock](dependencies.py) downloads the JVM jars from Maven Central and checks their SHA-256 digests. No Kotlin runtime ships in the app.

```sh
python3 Replay/oracle.py ../Flow
```

To exercise the return trip through Kotlin, keep the generated JVM classes, then run the two commands below. Only the synthetic fixtures are read. Temporary Swift exports go under .build.

```sh
bash Replay/run.sh --exchange
python3 Replay/oracle.py ../Flow --exchange
```

[oracle.py](oracle.py) verifies the commit and the app/src worktree. It builds a JVM test set in .build/engine and runs JUnit before [Driver.kt](Driver.kt) writes the trace. Regeneration also replaces Tuba/FlowVocabulary.json, Tuba/FlowEmbedding.json and Tuba/Flow-License.txt. Review those changes together. Never derive expected values from Swift. Use a fresh build directory when changing the pin or test adapters.

The driver fixes time at 1767618000000 milliseconds since the epoch, locale en-US, time zone UTC and random seed 7. The tests include additional named time zones. [android.py](android.py) provides an in-memory DataStore, empty content and auxiliary lookups, Android types and disabled AI list filtering. The adapters replace clock and random inputs, inject a profile and capture intermediate values. The pinned checkout stays untouched. The small vector trace still reconstructs the weight and damping in the driver. The larger trace now executes FlowNeuroEngine, the tech viewer training scenario, HomeReplay and Flow's own storage serialization. As in Flow's benchmark, title searching is disabled and ranking jitter is zero. The Shorts benchmark uses its own identity ranking callback. It records batches at the queue boundary so the Swift pager can consume the same data.

[Snowball 3.1.1](https://snowballstem.org/dist/libstemmer_c-3.1.1.tar.gz) supplies the native UTF-8 stemmers for English, French, Spanish, Italian, Portuguese, German and Russian. The archive SHA-256 is `0e82fb0e29006cad2831b4b25980a1dae85959c6a1faaaf96547f551e352042a`. The runtime and generated sources under Tuba/Snowball retain the [Snowball license](../Tuba/Snowball/Snowball-License.txt). The bridge reuses per-thread stemmers on POSIX and falls back to per-call allocation on Windows. New profiles initialize their key language from the device locale. Existing profiles without a stored key language retain the original English default.

Tuba tracks unique played intervals across explicit seeks. Recent-interest vectors use engagement weights, with skips removing tentative opens. These Tuba-specific decisions are covered separately from the pinned Android fixtures.

## What passed locally

On Windows the Kotlin runner reported 285 tests in 34 suites. 284 passed and one recorded-snapshot test skipped because no personal recordings were supplied. The Swift 6.2 portable replay reported zero discrepancies. Upstream unit tests and cross-language comparisons measure different things.

| Stage | Compared across Kotlin and Swift |
| --- | --- |
| Text and context | 135 stemming cases, 290 language decisions including abstentions, 12 token lists, topic vectors, scalar traits and packed title embeddings, 244 hourly bucket checks in UTC, Chicago, Kathmandu and Tokyo |
| Learning | 19 partial watches from an empty profile, global, recent and Shorts updates at every step, resulting persona, a bootstrap vector, four category penalties, regular and Shorts decisions at 12 positions |
| Discovery and scoring | Seeded draws, early and established queries, rotation, six graph weights, regular and Shorts seed selections, recent interest strength, impression gate and recount boundary, four candidate scores and diversity order |
| Home and Shorts | 12 combinations of target size, maturity and subscriptions on small pools, quotas, order and consumed Shorts, four spacing cases, 30 pagination decisions, fit penalties and order, two full Home pages from 120 candidates each with neutral and learned lane shares |
| Trained Home | 150 opens and 150 watches from an empty profile, 26 intermediate vectors, document frequencies, evidence, affinity pairs, channel profiles, global, recent and time vectors, persona and stability, title and metadata spellings and their vote counts. Both trained and imported states match the discovery query, 54 scored candidate feature vectors and scores, lane inputs and 14 ordered cards before layout. |
| Interests | The trained and restored viewer produce the same Home chip, its 13 topics, label and mass. Four additional observations cover category grouping, subtopics, stable masses, the 30 percent change threshold and daily refresh. |
| Negative feedback | Three successive markNotInterested actions on that profile, global, recent and time-bucket topic maps, channel scores, rejection keys and counts, suppressed IDs and timestamps, and penalties at 0, 15, 30, 60 and 90 days. |
| Shorts pager | The upstream ShortsFeedBenchmark at seed 7 supplies lane offers. Swift retains the unserved queues, tracks consumed IDs and carries channel spacing across 30 pages. All 480 unique IDs agree in order. |
| Taste and music | Ten pick labels including phrase boundaries, learned interests and groups separate from picks, five music milestones, artist and rotation values, discovery appetite, co-listens, Quick Picks, Radio and Discover order, daily seeds and heavy rotation. The Kotlin MusicBrainStorage export survives Swift import and re-export as an equal JSON object. Learned and imported music taste summaries agree on artists, appetite, maturity, play and track counts, heavy rotation count and all eight listening buckets. |

Swift-only checks exercise queued learning, seek and interruption handling, like/save/hide/search, private mode, deduplicated impressions, cold pagination, partial discovery failure and retry, V2 migration, relaunch, bootstrap, profile edits, both JSON round trips, malformed data and reset with pending work. The Settings navigation test needs an iOS simulator.

[Exchange.kt](Exchange.kt) read both Swift exports with Flow's Kotlin deserializers. The reserialized video profile and music model matched the synthetic originals. The test compares structured fields and ignores JSON object key order. It does not exercise the Android file picker or iOS document provider.

For a local timing check, run `bash Replay/run.sh --bench`. After comparison warms the model, this ranks 512 variants of the 12 records with 100 rotating channel IDs, 100 times. It excludes startup, network calls, feed assembly and rendering. A Windows Swift 6.2 optimized run after the pacing optimization took 4.32 seconds for 100 iterations, with 5,300 results. This run preceded the final display spelling and interest button changes. Treat timings as local observations. The devices and compared workloads differ from the older WSL benchmark.

Run `bash Replay/run.sh --quality` for traced assembly latency, distinct dominant topics and repeated watched IDs in the first ten displayed cards. Both the imported and trained profiles run. The fixture removes watched videos before ranking, so the repeat check is a guard. Set `FLOW_LABELS` to a local JSON file mapping every eligible snapshot candidate ID to an independent relevance judgment from 0 to 3, or -1 for a skip, to also report Precision@10, NDCG@10 and skip rate. These metrics need real judgments. The Kotlin order is never treated as a relevance label.

## Remaining differences

| Subsystem | Coverage boundary |
| --- | --- |
| Text and learning | Swift segmentation can differ from Android ICU. Title reading, locale-sensitive normalization, unseen phrases, long-term maintenance, co-watch memory, neighbours and persona transitions need more paired histories. |
| Playback | Player timing, interruptions, repeats, seeking, background playback and late metadata need device comparison. Tuba cannot infer missing category, tags, duration, exact upload times or historical skips. |
| Home | One fully scored synthetic scenario plus two larger identity-ranked pages. Multi-wave fetching, graph convergence, RSS backlog and continuation queues still differ. Tuba permits missing age or duration and can fall back to the public catalog if learned discovery is empty. That fallback applies only to unassigned inputs. |
| Shorts | The paired pager starts with offered batches. It does not validate network request order, chain selection, late title enrichment, full source replenishment or player prefetch timing. |
| Taste and persistence | The temporary subject action uses the dominant topic fallback, while Flow first tries its title reader. Imported chip masses and channel uploads are preserved. Home buttons open Tuba searches when tapped with discovery enabled. Category-specific browsing, missing category metadata, imported tie order and managing the full Android memory cache still differ. Video schema 21 and music schema 1 need testing with real device exports. Backups contain sensitive viewing data. |
| Music | The separate model learns from identified Music and Topic-channel playback and supported actions. Mixes use local tracks. The Android music catalog, artist detail lookups, background graph expansion, complete statistics ledger, backfill and full music screens remain different. |

The local V3 archive is read back after migration and the V2 copy is retained until explicit reset. Importing Takeout updates Tuba's watched index. Using that history to teach the recommender requires the separate history action in Manage profiles. It learns from available titles and dates without inventing progress, impressions, session boundaries or skips. Account For You exclusions are applied outside the reference ranker. Public Explore can return different rows for the same profile. Recent interests refer to recent plays and are independent of the Live tab.

Discovery is opt-in. Tuba can send up to two searches, one related seed and two channel requests per plan, with three concurrent requests and a four-second cancellation timer. YouTube may return different candidates, metadata and continuations to different clients. Compare the input records first when diagnosing a live mismatch.

## iOS verification still required

The Windows checks parsed all Swift sources and compiled the portable core. They provide no iOS build, simulator, IPA or device result. On a device, compare initial Home load and pull-to-refresh with discovery off and on. Debug builds print elapsed time to committed Home data outside private mode. Measure first rendered usable rows separately in Instruments. Exercise failed requests, retry, pagination, Shorts swiping and preloading, landscape fullscreen, live edge controls and locked-screen audio. Verify state after a private session, relaunch, imported watch history and each profile action. Compare an actual Android export in both directions before relying on a backup.
