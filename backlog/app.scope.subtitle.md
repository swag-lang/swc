# Swag Scope Subtitle Viewer Backlog

This backlog covers standalone subtitle files: timed transcript navigation, source and
styled views, timing checks, and clipboard interchange. Playback and in-player subtitle
presentation live in [app.scope.video.md](app.scope.video.md).

### app.scope.subtitle.002 — Subtitle syntax, styling, and diagnostics disappear in transcript mode

- Evidence: cue identifiers, WebVTT settings, voice-to-text ranges, ASS styles, positioning and
  comments cannot be inspected or traced back to source. The normalized SubRip export reports
  the format and discarded-cue count before writing. Reuse that accounting for source diagnostics.
- Next: add Normalized, Styled Preview, and Source modes sharing exact cue/source ranges.
- Done when: switching modes preserves the cue, each authored voice span can be traced to its
  text range, warnings point to the source, supported styling and placement can be previewed
  safely, and unsupported constructs remain visible.
- Related: std.video.052

### app.scope.subtitle.003 — Subtitle timing cannot be checked against media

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

- Evidence: the transcript shows overlap groups, minimum duration filtering and aggregate counts.
  `Subtitle.Track` sorts cues by start time, so cue order in the file is lost in the view. Readers
  cannot jump through gaps, duration outliers, long lines or likely reading-speed problems.
  [Subtitle Edit](https://github.com/SubtitleEdit/subtitleedit/blob/main/docs/features/fix-common-errors.md)
  checks overlaps and offers line and timing checks.
- Next: preserve the original cue order and build a read-only findings list over source and
  presentation order, with configurable duration, gap, line-length and characters-per-second limits.
- Done when: each item names its rule and threshold and links to the affected cue or cue pair.
  Source-order timing problems remain visible after display sorting, and counts explain how
  whitespace, markup and grapheme clusters contribute to reading load.
- Related: app.scope.subtitle.002
