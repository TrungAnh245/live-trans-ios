# Live Translate Captions (iOS) — Design

Date: 2026-12-05 · Status: draft, awaiting approval

## Intent and why
The user watches video on their iPhone (any app) in languages they don't understand. They want speech from the video recognised and translated in real time, with the original text and the translation shown on screen while the video plays. iOS does not let one app read another app's audio or draw over it, so the design leans on two sanctioned mechanisms: a ReplayKit broadcast (system audio capture) and a Picture-in-Picture window (the only floating surface that stays above other apps).

## Goals
- Capture audio of whatever video app is playing on the iPhone (no microphone).
- Default engine: recognise and translate on-device (no API key, no cost, offline after language packs download).
- **User-selectable option in settings: use a cloud service** for speech recognition and/or translation instead (user supplies their own API key; the UI states that audio/text leaves the device). Both engines sit behind the same interface so the user can switch per session. Which cloud provider(s) is left to the builder (my call: pick one well-supported for en/ja/zh).
- **Source (spoken) languages: English, Japanese, Chinese (Mandarin).** User picks one before starting.
- **Target (translation) languages: English, Vietnamese.** User picks one before starting. (Source = target is disallowed/hidden.)
- Show original line and translated line, large and readable, updating while the person speaks (partial results) and settling when a sentence ends.
- Captions float above the video app via a PiP window.
- Built without a Mac: GitHub Actions (macOS runner) builds the app.

## Non-goals
- Languages beyond the above (kept easy to add later via the same language list).
- Recording, saving transcripts, accounts, App Store release.
- iPad/Mac support, Android.

## Anti-goals (a failure even if it technically works)
- Captions lag so far behind the audio that they're useless (target: translation of a finished phrase appears within ~2 s).
- Mic-based capture (echo/noise) instead of system audio.
- Broadcast extension crashing from memory limits after a few minutes.

## Constraints
- User develops on Windows; no Mac, no simulator. ReplayKit only works on a real device, so every test is: push → CI build → install → try.
- Broadcast extension memory limit is roughly 50 MB; it can't host heavy work. Apple's Translation framework needs a SwiftUI context in the main app, so translation runs in the main app, not the extension.
- **Minimum iOS 26** (user's device). Allows Apple's newer on-device speech APIs (SpeechAnalyzer) and the Translation framework.
- Install route: free Apple ID + unsigned `.ipa` from CI + Sideloadly/AltStore (re-sign every 7 days). Paid Apple Developer account + TestFlight is an optional upgrade. (My call; user said no account decision yet.) Free-account signing limits App Groups/extensions in some sideloading tools — a known risk, see spike.

## Approaches considered
- **A. Native app, ReplayKit + on-device Apple Speech/Translation, PiP captions.** *Chosen by the user.* Clean system audio, free, offline; cost: native complexity, no Mac, extension memory limits.
- B. Same, but cloud speech/translation only. Broader languages and accuracy; costs money, needs network. Now included as an opt-in engine alongside A's on-device default.
- C. Web app with microphone. Simplest, but noisy capture and can't float over video. Rejected.

## Design (as decided; internals left to the builder)
Parts:
1. **Main app (SwiftUI):** language pickers (source: en/ja/zh; target: en/vi), language-pack download helper, start button (system broadcast picker), caption renderer, translation (Translation framework), PiP controller.
2. **Broadcast Upload Extension:** receives app-audio sample buffers from ReplayKit and hands them to the main app (App Group shared container / IPC). Does minimal work to stay under the memory cap.
3. **Speech recognition:** on-device recognition of the audio stream in the chosen source language, producing partial and final results.
4. **Caption surface:** text rendered into frames shown through a Picture-in-Picture window (sample-buffer PiP) so it floats over the video app; also shown inside the main app.
5. **CI:** GitHub Actions workflow on a macOS runner that builds the app + extension and uploads an unsigned `.ipa` artifact.

Keep alive: the main app must keep running while the user is in the video app (background audio mode); builder to determine the reliable way.

## Delivery order (my call)
1. Spike (throwaway): CI build + install works with an extension; broadcast delivers audio; recognition + translation produce text for en/ja/zh → en/vi; PiP caption window shows up over another app. Report what iOS actually allows.
2. Build the real app on what the spike proved; if PiP caption proves unworkable, fall back to in-app captions (split use) and tell the user.

## Builder-check calls (my calls, not user decisions)
- Spike pass/fail criteria: (a) CI-built app with extension installs via free-account sideloading; (b) broadcast audio reaches recognition; (c) the pipeline survives 10+ minutes with the user in another app; (d) PiP caption floats over another app. The spike ends with a report to the user; the real app is not started until they approve.
- If keep-alive (c) fails: recognition moves into the extension if it fits the memory cap; if not, captions are shown only inside the main app and the user is told plainly.
- Translation: the translated line updates on pauses/sentence boundaries and throttled partials (not every partial); the original line updates continuously.
- Defaults: all system audio is captured (no filtering); start/stop via the iOS broadcast picker; an idle caption shows a "listening…" state.

## Left to the builder
Project layout, Swift concurrency details, IPC mechanism, sentence segmentation, caption styling/fonts/size controls, exact iOS minimum, sideloading tool specifics, how to confirm each language pair is supported on-device (en/ja/zh speech; en/vi translation) and what to do if a pair isn't.

## Open risks
- Free-account signing of an app with an extension + App Group may fail in some sideloaders.
- Apple on-device recognition quality for ja/zh in noisy video audio is unproven.
- PiP-for-text is a workaround, not a documented use; behaviour may differ by iOS version.

## Change 2027-01-01: captions anchored at the bottom, video watched in-app (user decision)
After trying the spike on device, the user rejected the floating PiP window: they want ordinary subtitles anchored at the bottom of the screen and only need video from the web. iOS does not allow drawing over other apps, so the app becomes a browser:
- Main screen: address bar, web page (inline video playback), caption bar overlaid at the bottom (original small, translation large; touches pass through).
- Audio capture stays on the ReplayKit broadcast extension (proven on the user's device). In-app capture without the broadcast step is a possible later simplification, untested.
- PiP captions and background keep-alive are removed. Languages, start/stop, broadcast button and status move to a settings sheet.
- Known limit: a video's native fullscreen player covers the caption bar.

## Change 2027-01-01 (2): audio taken from the page itself (user decision)
The user asked for audio to be captured without the screen broadcast. Measured on their device: in-app ReplayKit capture returns silence for web audio; an injected script does see the data YouTube appends to its audio SourceBuffer (ManagedMediaSource, WebM/Opus by default).
- Default audio source "Từ trang web": an injected script copies the bytes appended to audio SourceBuffers, reports WebM as unsupported so pages choose MP4/AAC, and reports the video's playback time. The app reassembles MP4 fragments, decodes them with AVAssetReader, recognizes ahead of playback and shows each sentence as a cue at its media time.
- "Phát sóng màn hình" stays as the second source for pages that do not use MSE (native HLS, direct files).
- Unverified on device as of this change: MP4 fallback on YouTube, fragment decoding, cue timing.
