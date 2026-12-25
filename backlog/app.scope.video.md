# Swag Scope Video Viewer Backlog

The Video viewer already performs progressive decode, frame-accurate indexed presentation for its
supported codecs, audio-clock synchronization, track selection, sidecar and embedded subtitles,
seeking, full-screen hosting, mute, and volume. This backlog owns professional playback and
inspection around `std/video`; codec implementation work remains in [std.video.md](std.video.md).

Reference product: [VLC](https://docs.videolan.me/vlc-user/desktop/3.0/en/basic/settings/adjustmentsandeffects.html) and [mpv](https://mpv.io/manual/stable/). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.video.001 — Playback rate stops at 2x and has no pitch-preserving mode

- Tags: #feature #ui #audio #video
- Evidence: the transport's playback-speed menu and Shift+Left/Right offer 0.25x–2x pitch-following
  rates through `Voice.setFrequencyRatio`; the silent clock scales with the rate, time labels stay source-time
  based, and the footer declares a non-1x rate, as it does under a recording. 2x is the XAudio2 default frequency-ratio
  ceiling. There is still no rate above 2x, no pitch-preserving mode, and no indication of the
  frame-drop/duplication policy.
- Next: measure a higher-ratio voice and a shared time-stretch path alongside Sound. Use
  [mpv's stretch filters](https://github.com/mpv-player/mpv/blob/master/DOCS/man/af.rst) as a
  reference for preserving pitch separately from changing the media clock.
- Done when: rate is keyboard adjustable, rates above 2x are offered or explicitly declined,
  A/V sync and subtitle timing hold at supported rates, frame scheduling declares drops, and reset
  returns exactly to 1x.
- Related: app.scope.audio.001

### app.scope.video.002 — Expose frame decode timing, picture type and preroll

- Tags: #feature #ui #video
- Evidence: the clickable clock accepts source time, Ctrl+Left/Right step through pictures in
  presentation order, and Go to Frame accepts a one-based picture number when the reader knows
  the frame count. Inspect Displayed Frame gives the current picture's one-based rank. For MP4
  movies it shows playback and raw media PTS with integer ticks and time bases, plus the sync status
  from an authored classic MP4 sync-sample table. FFprobe identifies frame 3 of MDN's flower video
  as a B-picture with playback PTS 2,002 and raw media PTS 4,004 on a 1/30,000 s clock.
  [Published MDN video](https://raw.githubusercontent.com/mdn/shared-assets/bce59dcddb61940e27bb690b1298b1b311a4a7cf/videos/flower.mp4)
- Next: retain and expose source DTS, coded picture type and preroll information where available.
  Extend inspectable source timestamps and sync metadata across containers. Expose exact frame
  addressing for progressively indexed files once known presentation ranges are distinguishable
  from estimated positions.
- Done when: the current PTS/DTS, picture type and keyframe state are inspectable wherever
  available, preroll is distinguishable from the displayed frame, and any frame addresses
  offered before complete indexing use verified presentation ranks.

### app.scope.video.003 — Video A/B ranges lack pointer selection and play-once preview

- Tags: #feature #ui #video
- Evidence: the host's shared playback mode can loop the whole file. `[` and `]`, or the lens, mark
  a passage at the playhead. Edit Loop Range accepts decimal seconds, timecode or relative offsets,
  calculates the range length and applies both positions without moving the playhead. The timeline
  highlights the range and the footer shows milliseconds. Scope and mpv accept the same 1.200–3.400 s
  passage in the MDN clip. The range still cannot be drawn on the timeline or played once.
  [Published MDN clip](https://raw.githubusercontent.com/mdn/shared-assets/ae5b843ec692b2d445405c17aed0af5dfcca985e/videos/learn/bug_video_640.mp4)
  [mpv loop options](https://github.com/mpv-player/mpv/blob/master/DOCS/man/options.rst)
  On the published Chrome animation, both players started at frame 31 and 1.001 s with
  B set to 2.002 s. mpv completed one pass and held frame 61. Scope was still playing
  after 2.77 s and displayed a different picture at 4.38 s with the A/B loop armed.
  [Published animation](https://raw.githubusercontent.com/GoogleChrome/samples/e794e5640cebaa53c227a013e063ae957534a17c/muted-autoplay/chrome-clip.mp4)
- Next: add a one-pass audition that starts at A and pauses at B on the existing source-time
  axis. Let readers draw and adjust the same boundaries with a pointer. Verify audio and
  subtitles at the B boundary and across repeated seeks to the range start.
- Done when: precise pointer selection complements the existing time and playhead controls, a range
  can play once, preroll stays hidden, audio and subtitles repeat in sync, and clearing the range restores
  normal end behavior.
- Related: app.scope.audio.002

### app.scope.video.004 — Temporary markers and sidecar chapter files are absent

- Tags: #feature #ui #video
- Evidence: container chapters and Matroska editions mark the timeline and drive the chapter
  commands, and deliberate seeks have a back and forward history. A reader cannot mark a time of
  their own, and a chapter list stored beside the video is ignored. Editions are numbered because
  the container reader does not report their titles.
- Next: read sidecar chapter files into the same `ChapterMarks`, then add named session markers
  to it.
- Done when: temporary named markers and sidecar chapters appear with the container's own at exact
  times, and markers export without modifying the video.

### app.scope.video.005 — Timeline previews do not show their decode cost

- Tags: #feature #ui #video
- Evidence: hovering, dragging and a slow paused seek preview the picture near the time. A picture
  is labelled exact only where the frame decodes alone, and pictures above 4096 × 2304 are not
  previewed. The timeline draws neither the clean points nor the places already previewed, and a
  decode in flight finishes its picture before a newer request starts.
- Next: mark the clean points `Reader.syncFrameAt` finds and the ready places.
- Done when: the timeline tells ready ranges from costly ones, and a long decode stops as soon as
  its preview is no longer wanted.

### app.scope.video.006 — Video geometry has no explicit transform controls

- Tags: #feature #ui #rendering #video
- Evidence: `ImageView.setDisplaySize` uses the decoder's integer display dimensions. For MP4 with
  declared pixel spacing, the technical sheet and thumbnail information preserve that ratio and
  compute the exact display aspect ratio separately. On the published *Tears of Steel* clip, the
  coded size is 800 × 332, the pixel ratio is 664:665, the integer display size is 799 × 332 and
  the exact display aspect is 320:133.
  [Published MP4](https://raw.githubusercontent.com/mdn/shared-assets/9c53b4017b49dc4fdadba1cdd764943ede9ce4a9/videos/tears-of-steel-battle-clip-medium.mp4)
  MP4 quarter-turn matrices orient the displayed video, thumbnails and still-frame exports.
  On the published Nokia 6.1 camera clip, the coded 1920 × 1080 picture is presented at
  1080 × 1920. The viewer still lacks aspect, rotation, clean-aperture, crop, mirror and
  stretch overrides.
  [Original camera clip](https://raw.githubusercontent.com/drewnoakes/metadata-extractor-images/7b56b649039c57903bcd5cbe9846ab81eb518ec4/mp4/Nokia%206.1.mp4)
  On the published p5.js MOV, Scope displays the authored 4:3 aspect and offers no aspect
  override. mpv changes the displayed shape from 4:3 to 16:9 and resets to the authored aspect
  while staying on presentation frame 61 at 1.993422 s. The reset restores the same picture.
  [Published p5.js video](https://raw.githubusercontent.com/processing/p5.js-website/1648d3ddc25e2b34adb971d766ac1fa22833166e/public/assets/fingers.mov)
  [mpv aspect override](https://github.com/mpv-player/mpv/blob/v0.40.0/DOCS/man/options.rst#L1595-L1614)
- Next: add a display-aspect override with a reset to the authored ratio. Keep the current frame
  and clock position when changing it. Expose the source clean aperture and display transform
  when available, then add other reversible overrides and Fit, Fill and Actual Pixels modes.
- Done when: source and effective geometry are visible, overrides are reversible, existing
  pan/zoom remains bounded, and subtitles and screenshots follow the chosen display transform.

### app.scope.video.007 — Extend source color and deinterlace diagnostics

- Tags: #feature #conformance #ui #rendering #video #image
- Evidence: for ISO-BMFF AVC, the Technical sheet reports the initial SPS range and H.273 color
  codes when declared. The original Sony A7M3 clip identifies limited range, BT.709 primaries
  and matrix, and IEC 61966-2-4 transfer, matching the FFmpeg header trace.
  [Published camera clip](https://raw.githubusercontent.com/drewnoakes/metadata-extractor-images/7b56b649039c57903bcd5cbe9846ab81eb518ec4/mp4/Sony%20ILCE-7M3%20%28A7M3%29.mp4)
  The selected ISO-BMFF visual sample entry has a separate `colr` section. The published
  [seascape MP4](https://raw.githubusercontent.com/drewnoakes/metadata-extractor-images/7b56b649039c57903bcd5cbe9846ab81eb518ec4/mp4/uuid540.mp4)
  declares `nclx` BT.709 codes and limited range in the container. The published
  [QuickTime rendition](https://raw.githubusercontent.com/drewnoakes/metadata-extractor-images/7b56b649039c57903bcd5cbe9846ab81eb518ec4/mov/xmp480qt.mov)
  declares `nclc` codes 6, 1 and 6 without a range field. MediaInfo attributes the QuickTime
  range to the AVC stream alone and the three codes to both the stream and container.
  The sheet still lacks ICC declarations, per-frame and other codec/container color information,
  chroma location, bit depth, HDR metadata, tone mapping, interlace handling and effective conversion details.
- Next: extend source and effective color inspection to other codecs and to changing declarations
  within a clip. Add temporary override and deinterlace controls as the video and pixel pipelines
  support them.
- Done when: source and output color facts are inspectable, unspecified values state defaults,
  HDR/tone-map and deinterlace modes are explicit, overrides reset cleanly, and a test chart verifies
  range and matrix handling.
- Related: std.pixel.001, std.pixel.image.019, std.pixel.003

### app.scope.video.008 — Attached subtitles have no full track-management workflow

- Tags: #feature #ui #video
- Evidence: same-stem sidecars are discovered; arbitrary supported files attach from the track
  menu or a drop on the picture. One manual attachment replaces the previous one after successful
  decoding. Timing belongs to the film's reading state. There is no explicit reload after edit,
  detach, encoding override, multiple simultaneous tracks, preferred-language policy, safe-area
  guide, or list of parse warnings. [mpv](https://github.com/mpv-player/mpv/blob/master/DOCS/man/options.rst)
  supports a secondary subtitle selection independently of the primary track.
- Next: add reload and detach to the existing attachment workflow, then a subtitle-track manager
  reusing the standalone viewer's diagnostics.
- Done when: arbitrary supported sidecars can be attached/reloaded/detached, encoding and FPS
  policy are visible, primary and secondary tracks can coexist, parse warnings link to cues, and
  language preference persists without hiding other tracks.
- Related: app.scope.subtitle.002, app.scope.subtitle.003, std.video.052, std.video.053

### app.scope.video.009 — Audio synchronization and channel output cannot be inspected or corrected

- Tags: #feature #ui #audio #video
- Evidence: audio delay is unavailable. Track descriptions omit channel layout, downmix matrix,
  default and forced flags, loudness and A/V drift.
- Next: expose the missing track metadata and measured clock drift. Add fine and coarse audio
  delay and a diagnostic downmix selector.
- Done when: drift and selected layout are visible, track flags survive selection, downmix policy
  is inspectable, and resetting the delay returns to the container timing.
- Related: app.scope.video.016, app.scope.audio.005

### app.scope.video.010 — Track and stream metadata have no complete media-information panel

- Tags: #feature #ui #video
- Evidence: the media panel shows format, codec, dimensions, aspect ratio, frame rate as a
  decimal and as a fraction, frame count, estimated overall bitrate and playable sound/subtitle summaries.
  For ISO-BMFF, it shows the major brand, minor version and ordered compatible brands declared in
  `ftyp`. On the published *Sintel* excerpt the values are `isom`, `512` and `isom`, `iso2`, `avc1`,
  `mp41`, matching the file and mpv.
  [Published Sintel excerpt](https://raw.githubusercontent.com/mdn/shared-assets/37a0345c926d16c18525f739d20f1361b48c2f39/videos/sintel-short.mp4)
  On the [published Echo clip](https://raw.githubusercontent.com/mediaelement/mediaelement-files/4d21a042353022326071acb0251ab75cd6bae114/echo-hereweare.mp4),
  mpv and FFprobe identify the native AAC and AVC track IDs as 1 and 2 and their authored
  language as `eng`. Scope shows the audio viewer ordinal `Track 1` with its codec, rate and
  channels and gives no native ID or language for either stream. Both native viewers showed
  presentation frame 31 at 1.000 s.
  Duration provenance, per-stream bitrate and time base, frame-rate mode, codec profiles, native
  stream IDs, languages, dispositions, tags, attachments and decoder warnings remain incomplete.
  Scope labels MP4's duration-derived rate as an average and lists a distinct presentation
  cadence after verifying uniform intervals across indexes of up to 65,536 frames. The published
  Big Buck Bunny excerpt has a sample-duration average of `288000/12019` and a 24 fps
  presentation cadence. Its 1/600 time base remains unavailable in the sheet.
- Next: show the native ID, language and title that `Reader.audioTrackInfo` and `Reader.track`
  publish, preserving the distinction between native IDs and viewer ordinals. Use the same stream
  grouping for the remaining facts and verify their ownership on files with several audio or picture
  tracks.
- Done when: the missing facts and original tags are inspectable by stream, rate provenance and
  variable cadence can be inspected across containers and long indexes, attachments open safely,
  warnings can link to track/time, and the report can be copied or exported.
- Related: app.scope.viewers.006

### app.scope.video.011 — Video cannot sample a contact sheet or compare frames

- Tags: #feature #ui #video #image
- Evidence: the paused picture's context menu copies the frame, saves it as PNG, or copies the
  position on the playback clock. Copy and save also appear in the lens. They decode the chosen
  picture again on a worker at its display dimensions, with bilinear scaling when they differ
  from the coded dimensions. Both picture outputs exclude subtitles.
  At presentation frame 61 of the published Processing clip, Scope saves `launch2-frame-61.png`.
  mpv configured with `%F-frame-%P` saves `launch2-frame-00:00:02.002.png` at the same playback
  PTS of 2.002 s. Scope also reports a raw media PTS of 2.068733 s in its frame inspector.
  The exported PNGs carry no embedded source timestamp.
  [Published Processing clip](https://raw.githubusercontent.com/processing/processing-video/988f21f232c6213a7eb3b9d8e8da723a5d7e4fc7/examples/Movie/Frames/data/launch2.mp4)
  [mpv screenshot naming](https://github.com/mpv-player/mpv/blob/v0.40.0/DOCS/man/options.rst#L4820-L4870)
- Next: let frame exports carry the playback timestamp and one-based rank in a portable
  filename or accompanying metadata. Label raw media time separately when available. Make the
  coded/display transform and color policy explicit, then add a bounded contact sheet for a
  selected range and a comparison of two frames.
- Done when: frame exports identify the timestamp, frame rank, decoded pixel format, transform,
  color conversion, and subtitle inclusion. Contact-sheet sampling is configurable and
  cancellable. Two frames open in the image comparison surface.
- Related: app.scope.image.006, app.scope.image.009

### app.scope.video.012 — Media identity and track choices are not resumed safely

- Tags: #bug #feature #robustness #video
- Evidence: saved transport settings apply only to the file version the video reader opened.
  Audio voices reopen their packet payloads by path. Saved state omits selected audio and subtitle
  tracks and manual attachments.
- Next: bind reopened sound to the file version that supplied its packet index. Match tracks by
  stable container IDs and preserve attachment ownership, the completion threshold and privacy
  controls.
- Done when: opted-in resume restores compatible track choices and attachments, replacements
  invalidate obsolete state, and one action forgets the saved history.
- Related: app.scope.viewers.003

### app.scope.video.013 — Video decode and presentation have no selectable performance path

- Tags: #feature #optim #gpu #video
- Evidence: the renderer presents planar CPU-decoded frames and can scale planes for linked panes.
  The viewer lacks hardware selection, copy cost, dropped and late frame counts, queue diagnostics,
  power policy and a decoder-path fallback. [mpv](https://github.com/mpv-player/mpv/blob/master/DOCS/man/options.rst)
  exposes hardware decode, copy-to-CPU and fallback choices.
- Next: expose timing and queue diagnostics. Define hardware decode and minimal-copy
  presentation while preserving codec correctness.
- Done when: decoder and renderer paths and fallback reasons are visible, drops and A/V drift are
  measurable, hardware frames agree with CPU references, device loss recovers, and deterministic
  CPU decoding remains selectable.

### app.scope.video.016 — Verify video clock correction against an audible output device

- Tags: #test #validate #audio #video
- Evidence: the viewer presents pictures at the time the sound reports, correcting its own
  clock with `followAudioClock`. A diagnostic run saw XAudio2's played-sample counter stay at
  zero with buffers queued, so `Voice.playbackPositionSeconds` never moved and the correction
  never fired; that run did not establish whether the process had a working audio endpoint.
  The functional `viewers/video/video.swg` checks also cover pending decoded sound ranges and
  window-relative positions with `.NoSound`; those do not establish audible device behavior.
- Next: play a video with sound on a machine whose output is audible and log
  `playbackSampleFrame` against the wall clock for a minute.
- Done when: the sample cursor tracks real time, `followAudioClock` corrects a deliberately
  skewed video clock, and the 0.1 s dead band is shown not to cause visible stutter.

### app.scope.video.017 — Verify bounded first-frame publication in a mixed native viewer session

- Tags: #flaky #validate #investigate #concurrency #video
- Evidence: a full headless run previously stalled in the H.264 replacement scenario. The
  `viewers/video/video.swg` replacement and decoder-queue tests now skip JIT, where work may run
  inline. Native mixed-viewer reproduction and the first-frame timeout policy remain unverified.
- Next: run the H.264 replacement repeatedly in a mixed native test selection, retaining the
  preceding viewer order and inspecting scheduler ownership if a wait fails to resolve.
- Done when: repeated opens always publish a frame or a bounded failure, no first-frame wait
  leaves unfinished decoder work behind, and both isolated and mixed-viewer sessions finish.

### app.scope.video.018 — Navigate captions in a transcript synchronized with video

- Tags: #feature #dedup #ui #video
- Evidence: the Film viewer paints cues for the selected subtitle track. Only the standalone
  subtitle viewer offers cue search, overlap bands and cue-aware copy. [Subtitle Edit](https://github.com/SubtitleEdit/subtitleedit/blob/main/docs/features/audio-visualizer.md)
  synchronizes subtitle-list selection with video and the waveform timeline.
- Next: reuse the transcript with the active embedded or sidecar track, keeping source cue time,
  applied subtitle delay and film position distinct.
- Done when: searching or stepping cues can seek the film, the transcript can follow playback,
  copying preserves source timing, and changing tracks or hiding the transcript preserves playback.
- Related: app.scope.subtitle.002, app.scope.subtitle.003, app.scope.video.008

### app.scope.video.019 — Choose an alternate playable picture track

- Tags: #feature #ui #video
- Evidence: Matroska chooses one enabled default/playable picture track. The viewer offers audio
  and subtitle selectors, but no alternate video angle or representation even when its codec is
  supported. [mpv](https://github.com/mpv-player/mpv/blob/master/DOCS/man/options.rst) exposes video
  track selection alongside audio and subtitles.
- Next: offer the picture tracks `Reader.track` lists and add a cancellable switch on the
  existing media timeline.
- Done when: a multi-picture fixture can switch angles at the current source time, audio and
  captions continue when compatible, failed alternates explain their status and leave the prior
  picture available, and default tracks remain automatically selected.
- Related: app.scope.video.010, app.scope.video.012

### app.scope.video.021 — Generate a transcript for a film without subtitles

- Tags: #feature #audio #video
- Evidence: the Film viewer paints cues only from embedded or sidecar subtitle tracks; a film
  without one has no text to read, search or copy.
- Next: decode the selected sound track to 16 kHz mono PCM, transcribe it with std.neural.010
  in the background, and present the result as a recognized subtitle track in the transcript of
  app.scope.video.018. Register `scope.video.transcribe` and offer saving the track as SRT.
- Done when: a film without subtitles gains a timed transcript that follows playback and seeks
  it, the track is marked as recognized with its model and language, progress and cancellation
  are visible, and playback never stalls while it runs.
- Related: std.neural.010, app.scope.video.018, app.scope.search.007

### app.scope.video.022 — Choose a program of a transport stream

- Tags: #feature #ui #video
- Evidence: a transport stream can carry several programs. `Reader.program` lists them and
  `Reader.open` takes the one to play, but the viewer always opens the first one with decodable
  pictures and does not say that others exist.
- Next: name the programs beside the audio and subtitle tracks and reopen the stream on the
  chosen one.
- Done when: a multi-program fixture opens on its default program, each playable program can be
  chosen from the track menu and by command, and the other choices keep working after the switch.
- Related: app.scope.video.019

### app.scope.video.023 — Take the picture of the subtitle menu once the sound is ready

- Tags: #test #flaky #audio #video
- Evidence: on a machine that runs four other jobs, the golden `menus.video.subtitles.fr.paper`
  (`tests/interactions.swg:56`) failed once with 462 different pixels: the volume was still grayed out, as it is before
  the audio track opens. The same program passes this test when it runs alone.
- Evidence: every capture of a film now goes through `pinVideoFrame`, which waits for the index and the sound tracks.
  It passes on an idle machine; it was not repeated under load.
- Next: make the test wait for the audio track before it takes the picture.
- Done when: the test passes while other jobs use every processor.

### app.scope.video.024 — Explain the intermittent failure of the picture subtitle seek test

- Tags: #test #flaky #video
- Evidence: `Subtitles stored as pictures follow a seek` (`tests/cases/functional/viewers/video/video.swg`)
  failed once in a Linux Release run of the whole module with `subtitle cue index exceeds the cue
  count`, on the decoding of cue 3 of `mkv/pgs/generated-pgs.mkv`. The next runs passed.
- Next: check whether the test can read the picture track before all of its cues are indexed, and
  wait for them if so.
- Done when: the cause is known and the test no longer fails on a loaded machine.
