# FlowNeuro reference replay

The baseline for this private Swift port is [Flow Android Client](https://github.com/Flow-Tube/Flow) at [a1e067b06548c23d0bec569b56c79db8705e15f6](https://github.com/Flow-Tube/Flow/tree/a1e067b06548c23d0bec569b56c79db8705e15f6). Copyright (C) 2025–2026 Flow | A-EDev. The [upstream GPLv3 license](../Tuba/Flow-License.txt) accompanies the port.

**Status — partial parity.** A successful replay establishes agreement on the recorded inputs and on the stages listed below. The full Android app, the SwiftUI routes and the two live feeds are outside this comparison.

## Run the committed fixtures

Run from the Tuba repository root. XcodeGen includes [FlowReference.json](../Tests/FlowReference.json) in the test bundle and the two generated model resources in the app. The existing test scheme includes [FlowReplayTests](../Tests/FlowReplay.swift). The replay needs neither YouTube nor an account. The normal iOS build still resolves its package dependencies.

On macOS with Xcode 26.6 and XcodeGen 2.44.1, run the existing commands.

```sh
bash scripts/build.sh
bash scripts/test.sh
```

To run only the portable comparison and engine route checks with Swift 6 and Python 3, use the following commands in a shell with a configured Swift SDK.

```sh
python3 Replay/portable.py
swiftc -swift-version 6 -parse-as-library -D FLOW_PORTABLE \
  .build/Portable.swift Tuba/FlowText.swift Tuba/FlowAssembly.swift \
  Tuba/FlowRanking.swift Tuba/FlowMusic.swift Tuba/FlowPlan.swift \
  Tuba/FlowStorage.swift Tests/FlowReplay.swift -o .build/flow-replay
.build/flow-replay
```

The portable script extracts the app's Clip, Feed and age parsing code, omits UI metadata and includes FlowNeuro.swift. It uses the production engine and loads resources from the working tree. A discrepancy exits with a failure. String keys, decisions, packed vectors and ordered IDs must match exactly. Floating point values must be finite and within an absolute tolerance of 1e-8.

## Rebuild the reference

Use a clean checkout of the pinned commit, Python 3, Git and a JDK with java and javac available. This run used JDK 25.0.2, Kotlin 2.2.21 and ICU4J 77.1. On first use the [dependency lock](dependencies.py) downloads the JVM jars from Maven Central and checks their SHA-256 digests. No Kotlin runtime ships in the app.

```sh
python3 Replay/oracle.py ../Flow
```

[oracle.py](oracle.py) verifies the commit and the app/src worktree. It builds a JVM test set in .build/oracle and runs JUnit before [Driver.kt](Driver.kt) writes the trace. Regeneration also replaces Tuba/FlowVocabulary.json, Tuba/FlowEmbedding.json and Tuba/Flow-License.txt. Review those changes together. Never derive expected values from Swift. Use a fresh build directory when changing the pin or test adapters.

The driver fixes time at 1767618000000 milliseconds since the epoch, locale en-US, time zone UTC and random seed 7. The tests include additional named time zones. The adapters provide a video data class, empty content storage, disabled AI list filtering and resource placeholders. They extract pure functions from Android-dependent files, substitute the clock and seeded random stream, and leave the checkout untouched. The learning trace reconstructs the event weight and damping in the driver and invokes Flow's vector routines. It does not execute the Android singleton or DataStore. The full Home fixtures use an identity ranking callback to isolate lane building, mixing and layout from candidate scoring.

## What passed locally

The Windows run passed 203 Kotlin tests in 22 suites. These cover scoring, vector math, evidence, languages, clusters, recent interests, phrases, graph and Shorts seeds, impression counting, Home assembly, lane mix, subject spacing, load-more policy, Shorts assembly, mixer and quotas, music learning, ranking and mixes, plus taste topics and groups. The separate Swift 6.2 portable executable reported zero discrepancies. Kotlin test counts and cross-language comparisons measure different things.

| Stage | Compared across Kotlin and Swift |
| --- | --- |
| Text and context | 290 language decisions including abstentions, 12 token lists, topic vectors, scalar traits and packed title embeddings, 244 hourly bucket checks in UTC, Chicago, Kathmandu and Tokyo |
| Learning | 19 partial watches from an empty profile, global, recent and Shorts updates at every step, resulting persona, a bootstrap vector, four category penalties, regular and Shorts decisions at 12 positions |
| Discovery and scoring | Seeded draws, early and established queries, rotation, six graph weights, regular and Shorts seed selections, recent interest strength, impression gate and recount boundary, four candidate scores and diversity order |
| Home and Shorts | 12 combinations of target size, maturity and subscriptions on small pools, quotas, order and consumed Shorts, four spacing cases, 30 pagination decisions, fit penalties and order, two full Home pages from 120 candidates each with neutral and learned lane shares |
| Taste and music | Ten pick labels including phrase boundaries, learned interests and groups separate from picks, five music milestones, artist and rotation values, discovery appetite, co-listens, Quick Picks, Radio and Discover order, daily seeds and heavy rotation |

Swift-only checks exercise queued learning, seek and interruption handling, like/save/hide/search, private mode, deduplicated impressions, cold pagination, partial discovery failure and retry, V2 migration, relaunch, bootstrap, profile edits, both JSON round trips, malformed data and reset with pending work. The Settings navigation test needs an iOS simulator.

For a local timing check, add `-O` to the Swift build above and run `.build/flow-replay --bench`. After the comparison warms the model, the benchmark ranks 512 numbered variants of the 12 records with 100 rotating channel IDs. On Windows, 100 iterations took 3.72 seconds, about 37 ms per ranking, with 5,900 results after diversity filtering. This excludes model startup, networking, feed assembly and rendering. The earlier WSL benchmark used a different corpus and runtime.

## Remaining differences

| Subsystem | Coverage boundary |
| --- | --- |
| Language and learning | A generated vocabulary and segmentation rules approximate ICU and Snowball on unseen words. Full phrase and title evidence, locale-sensitive normalization, adaptive document counts, long histories, channel, co-watch and neighbour updates, maintenance and all persona transitions need broader paired traces. |
| Playback | Native position samples include seeks. Shorts completion is counted once per tracked play. Real interruptions, repeats, player changes, background playback and late metadata have not been compared on-device. Tuba cannot infer missing category, tags, duration, exact upload times or historical skips. |
| Home | The runner exercises HomeFeedAssemblyTest and HomeLaneMixTest. HomeReplay, HomeReplayFixtures and HomeReplayTest still need the Android snapshot, storage and full ranking adapters. The scored four-item test and the full identity-ranked pages are separate. Multi-wave fetching, graph convergence, subject cooldowns, RSS backlog and exact continuation queues remain different. Tuba can retain candidates with missing duration or age. Its bounded retry checks available rows before final scoring. |
| Shorts | Lane and watch decisions are checked in isolation. Source replenishment, exhausted pools, exact pager timing and prefetch behavior need live tests. |
| Taste and persistence | Grouping, onboarding, boosts, blocks, channel memory, discovery preview and separate profile management are implemented. External video schema 21 and music schema 1 transfer a subset. Android round trips, all controls, chips and graph state are unverified. Exports contain sensitive viewing data and omit session state and local caches. |
| Music | A separate model learns from identified Music and Topic-channel playback and supported actions. Mixes use locally available tracks. Missing artist and genre metadata, the dedicated Android music catalog, background graph expansion and the full music screens remain different. |

The local V3 archive is read back after migration and the V2 copy is retained until explicit reset. Importing Takeout updates Tuba's watched index. Using that history to teach the recommender requires the separate history action in Manage profiles. It learns from available titles and dates without inventing progress, impressions, session boundaries or skips. Account For You exclusions are applied outside the reference ranker. Public Explore can return different rows for the same profile. Recent interests refer to recent plays and are independent of the Live tab.

Discovery is opt-in. Tuba can send up to two searches, one related seed and two channel requests per plan, with three concurrent requests and a four-second cancellation timer. YouTube may return different candidates, metadata and continuations to different clients. Compare the input records first when diagnosing a live mismatch.

## iOS verification still required

The Windows checks parsed all Swift sources and compiled the portable core. They provide no iOS build, simulator, IPA or device result. On a device, compare initial Home load and pull-to-refresh with discovery off and on. Debug builds print elapsed time to committed Home data outside private mode. Measure first rendered usable rows separately in Instruments. Exercise failed requests, retry, pagination, Shorts swiping and preloading, landscape fullscreen, live edge controls and locked-screen audio. Verify state after a private session, relaunch, imported watch history and each profile action. Compare an actual Android export in both directions before relying on a backup.
