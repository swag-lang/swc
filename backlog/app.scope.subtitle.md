# Swag Scope Subtitle Viewer Backlog

This backlog covers standalone subtitle files: timed transcript navigation, source and
styled views, timing checks, and clipboard interchange. Playback and in-player subtitle
presentation live in [app.scope.video.md](app.scope.video.md).

Reference product: [Subtitle Edit](https://github.com/SubtitleEdit/subtitleedit/blob/main/docs/features/audio-visualizer.md). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.subtitle.002 — Subtitle syntax, styling, and diagnostics disappear in transcript mode

- Tags: #feature #ui #rendering #video
- Evidence: Inspect Cue shows the selected cue's times and plain text alongside its authored
  WebVTT identifier and literal timing-line settings when present. In WAI-Tools video 1 it retains
  `align:middle line:79% position:50% size:58%` on cue 1, where Chromium exposes effective
  alignment `center`, a 79% line, 50% position and 58% size.
  [Published WAI-Tools captions](https://raw.githubusercontent.com/w3c/wai-website/96339049b93cef75925c7ef117ebaae1c6c192bc/content-images/about/wai-tools/video1.vtt)
  Inspect Cue Source shows and copies the original WebVTT timing line, identifier and payload
  of the selected cue, with its source line. Cue 5 in WAI's Speech Recognition captions includes
  `<v Tablet user>` at line 15 and 18.020–20.000 s, matching Chromium's native cue text. Normalized
  SubRip export retains cue times and plain text and reports the format and discarded-cue count.
  [Published Speech Recognition captions](https://raw.githubusercontent.com/w3c/wai-website/96339049b93cef75925c7ef117ebaae1c6c192bc/wai-videos/perspectives/en/perspectives_speech-recognition.en.vtt)
- Next: add styled preview and document-level source navigation, including comments and
  discarded records. The transcript names the voices of a cue above its words
  (`Track.cueVoice`); link each one to its exact text range within the cue.
- Done when: switching modes preserves the cue, each authored voice span can be traced to its
  text range, warnings point to the source, supported styling and placement can be previewed
  safely, and unsupported constructs remain visible.
- Related: std.video.052

### app.scope.subtitle.003 — Subtitle timing cannot be checked against media

- Tags: #feature #ui #video
- Evidence: the information sheet counts the cues that start before the one before them has ended
  and gives the shortest time a cue stays on screen; the track orders its cues by start, so cues
  written out of order are not reported. The standalone subtitle viewer has no way to associate a
  video or sound file, overlay cues, visualize waveform/frame timing, or apply a temporary delay and
  frame-rate conversion. [Subtitle Edit's audio visualizer](https://github.com/SubtitleEdit/subtitleedit/blob/main/docs/features/audio-visualizer.md)
  aligns waveform or spectrogram detail with the video playhead and cue boundaries.
- Next: let the reader attach one local media file without modifying either input and reuse the
  existing video subtitle overlay and media clock.
- Done when: cues preview over media and the current frame or waveform range follows the selected
  cue. Delay and FPS conversion are reversible session settings; both inputs remain intact.
- Related: app.scope.subtitle.005, app.scope.audio.003, app.scope.video.008

### app.scope.subtitle.005 — Report cue timing and reading-load findings with explicit thresholds

- Tags: #feature #ui #video
- Evidence: the transcript shows overlap groups, minimum duration filtering and aggregate counts.
  Inspect Cue shows the reading speed from transcript Unicode code points, with controls excluded.
  Cue 12 in the French W3C WAI conformance-evaluation track counts 88 code points over 3.780 s
  (23.28 characters/s). `Subtitle.Track` sorts cues by start time, so cue order in the file is
  lost in the view; the sheet only counts the WebVTT cues written out of order and gives the
  source line of the first. Readers cannot jump through gaps, duration outliers, long lines or
  cues above a chosen reading-speed threshold.
  [Published WebVTT](https://raw.githubusercontent.com/w3c/wai-website/96339049b93cef75925c7ef117ebaae1c6c192bc/wai-videos/evaluating/conformance-evaluation.fr.vtt)
  [Subtitle Edit](https://github.com/SubtitleEdit/subtitleedit/blob/main/docs/features/fix-common-errors.md)
  checks overlaps and offers line and timing checks.
- Next: preserve the original cue order (`Track.cueSourceLine` is kept for WebVTT only) and build a read-only findings list over source and
  presentation order, with configurable duration, gap, line-length and characters-per-second limits.
- Done when: each item names its rule and threshold and links to the affected cue or cue pair.
  Source-order timing problems remain visible after display sorting, and counts explain how
  whitespace, markup and grapheme clusters contribute to reading load.
- Related: app.scope.subtitle.002
