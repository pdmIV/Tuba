# Tuba watch screen proposal

This proposal covers regular videos in portrait and landscape. The Shorts viewer and mini-player keep their current layouts.

## Recommended layout

Start the video directly under the safe area. Everything below it scrolls while the player stays in place. In the supplied screenshot, the sheet handle and “Adaptive HLS” toolbar occupy roughly 60 points above the picture. Moving those controls onto the video when tapped should reclaim most of that height.

| Region | Visible at rest | Interaction |
| --- | --- | --- |
| Video | Unobstructed picture | Tap once for controls. Swipe down to minimize. Double-tap left to rewind or center/right to advance ten seconds. Hold right for 2× and release to restore speed. |
| Title and metadata | Two lines maximum, a small disclosure chevron, then one subdued views and date line | Tap the entire block for full title, description, chapters and playback details. |
| Channel | Channel name and a compact Follow or Following button | Tap the name for the channel. Keep Follow clearly local until write access exists. |
| Actions | One fixed row with Like, Comments, Share, Save and More | No horizontal scrolling. Fill active icons, label the saved state and reserve accent color for selection. |
| Up next | Section title with a compact autoplay toggle | Display the next video immediately below. Show a queue count only when the queue contains items. |
| Recommendations | Thumbnail, title, channel, short metadata line and overflow button | Keep the thumbnail and title tappable. Put queue, hide and playlist actions in the overflow menu. |

## Player controls

- Place **Minimize** at the top left and **Captions** and **Settings** at the top right. Hide captions when unavailable. Keep an accessible Close action in More and on the mini-player. Remove the permanent close button beside settings to reduce accidental exits.
- Center **Play or Pause** over the picture. Show skip distance and temporary speed only during the gesture.
- Keep elapsed time, the seek bar, remaining time and **Full Screen** along the bottom. Retain AirPlay and Picture in Picture through the system controls.
- In **Settings**, put quality, playback speed and captions first. Group audio only, repeat and sleep timer underneath. Move formats such as Adaptive HLS and diagnostic information to a collapsed Details section.
- Use **More** for Play next, add to queue, add to playlist, web player, Open in YouTube and Close. Save goes straight to Watch Later, with a long-press for playlist choice. Keep that choice reachable through More as well.

Use one set of controls. Verify what AVKit already displays on each screen before adding an overlay. Keep the native full-screen and Picture in Picture transitions.

## Compact sizing

For a 390-point width, 16-point side margins leave 358 points. Five equal actions get about 71 points apiece. Use an icon above a short label, with at least 44 × 44 points per hit target. At large text sizes, switch to two rows or move Share and Save into More before a label clips. Keep a single comments entry that opens a resizable sheet. Avoid a second comments card unless it replaces that action.

## Implementation order and acceptance

1. Remove the persistent header, move format information into Details and check minimize, close, full screen and gesture behavior.
2. Replace the horizontal button strip with the fixed row. Consolidate duplicate actions and hide the empty queue indicator.
3. Compact the metadata and test one-, two- and four-line titles and long channel names. Show a queue button with its count as soon as a video is added.
4. Compare screenshots at 320, 390 and 430 points, landscape, light and dark appearance, and accessibility text sizes. Require no clipped controls, no visible “Queue 0”, no permanent format title and no overlap with captions or the home indicator. Verify VoiceOver can reach every gesture action and that single taps still reveal controls.
