# Swag Scope Audio Viewer Backlog

The Sound viewer already opens supported audio on a worker, streams playback through `std/audio`,
builds a bounded 4,096-column waveform, seeks, stops, mutes, and controls volume. This backlog owns
the professional listening and inspection surface; decoder and output-engine work remains in
[std.audio.md](std.audio.md).

Reference product: [VLC](https://docs.videolan.me/vlc-user/desktop/3.0/en/basic/playback.html). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.audio.001 — Audio playback has no rate above 2x or pitch-preserving mode

- Tags: #feature #design #ui #audio
- Evidence: a recording plays at the film rates, 0.25x to 2x, stepped with Shift and the arrows
  or from the lens, the pitch following the rate through `Voice.setFrequencyRatio`; positions stay
  in source seconds and the summary declares a rate other than 1x. There is no fine rate
  adjustment, no rate above the voices' 2x ceiling, no pitch-preserving mode or pitch shift, and no
  statement of resampling quality.
- Next: evaluate a bounded time-stretch path for speech and music, shared with the film player.
- Done when: speed is visible and keyboard adjustable, seeks and elapsed time remain source-time
  based, A/V-independent sound playback stays stable at supported rates, and unsupported pitch
  preservation is never implied.

### app.scope.audio.002 — Choose and audition an exact audio selection

- Tags: #feature #ui #audio
- Evidence: `[` and `]`, or the lens, mark where a looped passage starts and ends while listening
  (an end alone loops from the beginning); playback past its end goes back to its start, the
  wave shows the passage as a band and the summary names it, and Stop Looping in the lens clears
  it. The voice repeats the passage on its exact frames, without a gap. The summary writes them in
  seconds, and there is no pointer range selection, play-once or editable boundary.
- Next: add a source-frame-backed selection model to the waveform and transport.
- Done when: pointer and keyboard set a range, loop and play-once honor exact supported frame
  boundaries, start/end/duration are editable in time or frames, and selection survives zoom but
  not an incompatible file replacement.

### app.scope.audio.003 — Refine waveform inspection to sample resolution and add panning

- Tags: #feature #memory #ui #rendering #audio
- Evidence: **Inspect Waveform Range** accepts start and end source times, reports the visible
  bounds and span, and applies the same window to the combined or separate stereo envelopes.
  The window stays fixed during playback. Narrow mono or stereo little-endian PCM16 and PCM24
  ranges show signed samples at source precision from one background-decoded window of at most
  1,024 frames when the viewport has room for them. The wider overview uses the 4,096-column peak
  cache. The 64-frame view of the original VSCO snare at 44.1 kHz shows the same changes of sign
  as Audacity.
  [Published WAV](https://raw.githubusercontent.com/sgossner/VSCO-2-CE/440300901dfe9275fd84e0b7763af1f8443ae62e/VSCO%201%20Percussion/drums/snare/OldSnare/snare_f.wav)
  **Go to Sample Frame** seeks by the zero-based decoded sample frame on a local voice and
  shows the current frame when reopened. Scope and Audacity locate sample frame 480123 at 48 kHz on the published
  *Voices Around a Fire*. A linked scene uses its shared time axis.
  [Published WAV](https://raw.githubusercontent.com/mdn/shared-assets/9c53b4017b49dc4fdadba1cdd764943ede9ce4a9/audio/voices-around-a-fire.wav)
  With the published recording [Vibe Ace](https://raw.githubusercontent.com/librosa/data/6bdf74f2f0e5b1d3de450e52fe2a0b53e3d34a77/audio/Kevin_MacLeod_-_Vibe_Ace.hq.ogg),
  Scope and Audacity can both expand 10.000–12.000 seconds and show the transient near 11.6 seconds.
  Scope uses about 133 cached peak bins for that interval. Audacity can zoom further to the
  surrounding samples. The first 64 frames of the published 24-bit MFB Tanzbar kick sample show
  the negative excursion at frame 59 in Scope and Audacity. FFmpeg and the WAV bytes agree on
  the source value −1,521,099.
  [Published PCM24 WAV](https://raw.githubusercontent.com/zs-sz/MFB-Tanzbar-Sample-Pack-For-Elektron-Digitakt/a2291787bd8add49c0fcf6bc875059d903eb2dd7/samples/bd1/bd1_B.wav)
  For the published Processing Sound sampler AIFF, Scope still shows a symmetric peak envelope
  over the first 64 mono big-endian PCM16 frames. Audacity shows separate signed samples. FFmpeg
  and the AIFF bytes agree on the extrema −12,417 at frame 22 and +13,522 at frame 41.
  [Published PCM16 AIFF](https://raw.githubusercontent.com/processing/processing-sound/26e6146c3a3f4f3dc266322f14016bf4b14c369b/examples/Soundfile/Sampler/data/2.aif)
  The published `Big Brute Blues#24.aif` take from Takahiro Horikawa's GarageBand project
  confirms the same gap for big-endian PCM24. For frames [269,504, 269,568), Scope draws a
  symmetric envelope and Audacity shows signed stems. FFmpeg matches the 64 original PCM24
  samples, with −4,167,883 at frame 269,564 and +5,172,248 at frame 269,506.
  [Published PCM24 AIFF](https://raw.githubusercontent.com/thorikawa/futatsuno_sekai-music/34db78cc43e494329c4d21c99e6ba89df3f32e87/2worlds.band/Media/Audio%20Files/Big%20Brute%20Blues%2324.aif)
- Next: add multiresolution min/max/RMS waveform tiles, a bounded cache and panning. Extend the
  signed-sample view to big-endian PCM16 and PCM24, then to indexed decoders where practical.
- Done when: zoom reaches individual samples where the decoder permits, pan and overview stay
  synchronized, sample and frame jumps work, detail refines asynchronously, and memory is
  independent of recording duration.

### app.scope.audio.004 — Export the session markers of a recording

- Tags: #feature #ui #audio
- Evidence: an adjacent `.cue` sidecar is read without changing the media; matching `FILE` records
  contribute validated `INDEX 01` landmarks, and malformed, out-of-order, or out-of-duration times
  are omitted with a warning. The lens lists and filters labeled landmarks, previous/next marker
  actions seek through them, and a listener can add temporary session markers plus bounded
  back/forward seek history. Embedded, sidecar and session origins remain distinct. Markers and
  history last only for this viewer session. The wave shows the markers and the loops that WAVE, AIFF
  and CAF files hold, and plays each loop forward, whatever direction the file asks for. The length of a
  region that a marker opens is only in the report of `scope.sound.readMarkers`. The chapters of MP4
  and Matroska sound are such markers.
- Next: add a temporary marker export that preserves timebase and labels.
- Done when: embedded and sidecar landmarks show labels and times, previous/next and filtered list
  navigation work, temporary bookmarks can be exported without modifying media, back/forward
  history remains bounded to the session, and invalid cue timing warns.
- Related: std.audio.026

### app.scope.audio.005 — Audio channels cannot be auditioned or mixed independently

- Tags: #feature #ui #audio
- Evidence: two-channel recordings can switch between combined and separate peak envelopes on
  the same timeline. The native comparison on the published
  [Vibe Ace](https://raw.githubusercontent.com/librosa/data/6bdf74f2f0e5b1d3de450e52fe2a0b53e3d34a77/audio/Kevin_MacLeod_-_Vibe_Ace.hq.ogg)
  exposes the left and right channels also shown by Audacity. The voice still uses its source mix.
  Scope identifies four channels in the original Omnitone speech recording and draws one
  combined envelope. Audacity shows four independently soloable lanes. Over [25, 38) seconds,
  the second channel peaks at 9 PCM16 units while the third reaches 9,139. The WAV header gives
  the channel count, while the published demo documents FuMa order separately.
  [Published 4-channel WAV](https://raw.githubusercontent.com/GoogleChrome/omnitone/7839c134641260bef5456f8661e14a03426e81ad/examples/resources/4ch_B_FuMaNorm_FuMaOrd_speech.wav)
  · [Original playback mapping](https://github.com/GoogleChrome/omnitone/blob/7839c134641260bef5456f8661e14a03426e81ad/examples/foa-renderer.html#L61-L81)
  Missing controls include mute, solo, M/S, phase inversion, downmix policy, and a map of other
  channel layouts. Sample-level inspection remains in app.scope.audio.003.
- Next: extend the bounded channel envelopes to multichannel sources, with declared speaker
  labels or numbered lanes when roles are unavailable. Add a diagnostic channel mixer that feeds
  only the viewer voice.
- Done when: surround layouts have named lanes, mute/solo and common L/R/M/S views are
  available, the active downmix matrix is inspectable, clipping from mixing is reported, and reset
  restores source layout.

### app.scope.audio.006 — Audio has no spectrogram or frequency probe

- Tags: #feature #ui #rendering #audio
- Evidence: Scope shows time-domain envelopes and signed samples on supported narrow ranges.
  The first four seconds of Versilian Studios' published sustained flute recording show a steady
  envelope in Scope. Audacity's spectrogram on the same range separates persistent bands near
  880, 1,760 and 2,640 Hz, confirmed by a Hann-windowed analysis of the original left channel.
  [Published flute WAV](https://raw.githubusercontent.com/sgossner/VSCO-2-CE/440300901dfe9275fd84e0b7763af1f8443ae62e/Woodwinds/Flute/susNV/LDFlute_susNV_A4_v3_1.wav)
  [Sonic Visualiser](https://github.com/sonic-visualiser/sonic-visualiser#readme) also offers
  interactive spectrogram controls for pitch, noise bands and harmonics.
- Next: add cancellable multiresolution STFT tiles for the visible range with documented window,
  overlap, FFT size, scale, and magnitude units.
- Done when: linear/log frequency and amplitude scales are selectable, time/frequency probes
  report exact coordinates, settings and color map are visible, zoom refines tiles, and processing
  remains bounded and cancellable.

### app.scope.audio.007 — Locate signal-level findings and measure true peak and loudness

- Tags: #feature #conformance #ui #audio
- Evidence: the worker that builds the waveform measures every decoded sample as it goes, and once
  the whole recording has been read the information sheet states its sample peak and RMS level in
  dBFS and how many samples sit at full scale, the top of an 8-bit source counted where widening
  puts it. The levels cover all channels and the full recording at the decoder's PCM16 precision.
  Scope shows 0.0 dBFS sample peak, −13.9 dBFS RMS and 385 full-scale samples on Melissa
  Elliott's published *Rhythm Battle*. FFmpeg's EBU R128 filter on the floating-point decode of
  those same bytes measures +0.3 dBFS sample peak, +0.5 dBTP true peak and −11.0 LUFS integrated.
  [Published MP3](https://raw.githubusercontent.com/0xabad1dea/glorytales/b11b570de5b3072fc5f409a3e515a28e62ae56be/tracks/006-RhythmBattle-170BPM-noloop.mp3)
  Per-channel balance, clipping runs, silence ranges, DC offset, crest factor and navigation to
  signal findings are also missing.
- Next: make the existing scan range-aware, add per-channel peak/RMS/DC and
  clipping/silence intervals, then implement a BS.1770 true-peak and integrated-loudness pass at
  declared analysis precision where channel layout is known.
- Done when: units and thresholds are explicit, whole-file versus selection scope is visible,
  findings navigate to waveform ranges, sample peak is distinguished from true peak, and results
  include decoder/conversion provenance.

### app.scope.audio.008 — Show original audio tags and technical stream facts

- Tags: #feature #conformance #security #ui #audio
- Evidence: the information sheet gives duration, encoding, approximate payload bitrate, sample
  rate, channels and storage bits. It shows normalized tags from ID3v2, FLAC, Ogg Vorbis and Ogg
  Opus, and uses declared front artwork ahead of a folder image. Explorer album tiles favor
  folder artwork. The Technical sheet exposes literal Ogg text comments in packet order with
  copyable values. On the original Wesnoth *Underground*, it shows `COMPOSER`, `COPYRIGHT`,
  `DESCRIPTION`, `ENCODER`, `LICENSE` and `WEBSITE`. mpv exposes their values and labels the
  original `DESCRIPTION` field as `comment`.
  [Published Ogg Vorbis track](https://raw.githubusercontent.com/wesnoth/wesnoth/9b3950b708e38a1ed4858ca778835f6eea6784bb/data/core/music/underground.ogg)
  Native FLAC has its own literal source comments in Vorbis block order. Scope and mpv show
  `Software=Edison` and `COMMENTS=Recorded on 11/25/2014 in Edison.` from the
  [original LMMS percussion loop](https://raw.githubusercontent.com/LMMS/assets/bc09e0745c69c73bd6c3112122031e4963ce3876/Samples/Sample%20library/Loops/Industrial%20Percussion%20Loop%20%28Wet%29%20-%20140%20BPM.flac).
  The Technical sheet shows the Broadcast Wave source date, time, originator, timestamp in
  sample frames and extension version from the WAV `bext` chunk. FFprobe reads the originator,
  date, time and reference in [Microlag's published bass loop](https://raw.githubusercontent.com/stargatedaw/stargate-sample-pack/dbfd6ec52d4ed53b60bdbea5fc6adf295127c027/stargate-sample-pack/microlag/Loops/Bass_C_Minor_76BPM.wav).
  In Fugue State Audio's original coin recording, FFprobe reads the RIFF `LIST/INFO` date
  `2006-11-09` and both versions of Sound Forge from `ISFT`. On the guitar recording it reads
  the `bext` coding history for 44.1 kHz, 24-bit PCM from Sound Forge Pro 13.0. Scope shows the
  guitar's BWF origination date and omits those additional fields. The same author's tom has
  `LIST/INFO` date `2021-12-05` and `bext` origination date `2021-11-30`, supporting separate
  provenance for the two source fields.
  [Coin recording](https://raw.githubusercontent.com/stargatedaw/stargate-sample-pack/dbfd6ec52d4ed53b60bdbea5fc6adf295127c027/stargate-sample-pack/fugue-state-audio/found-sounds/coinshake2.wav)
  · [Guitar recording](https://raw.githubusercontent.com/stargatedaw/stargate-sample-pack/dbfd6ec52d4ed53b60bdbea5fc6adf295127c027/stargate-sample-pack/fugue-state-audio/guitar-fx/a-dive1.wav)
  · [Tom sample](https://raw.githubusercontent.com/stargatedaw/stargate-sample-pack/dbfd6ec52d4ed53b60bdbea5fc6adf295127c027/stargate-sample-pack/fugue-state-audio/drums/toms/synthkit-lotom.wav)
  The first published Untrusted copy of Skizofonik's *System* has a 128-byte ID3v1 trailer
  without an ID3v2 header. FFprobe and MediaInfo show `System`, `Skizofonik`, `Demo`, `2006`
  and `Electronic`. Scope opens the audio and falls back to its filename.
  [Published MP3](https://raw.githubusercontent.com/AlexNisnevich/untrusted/4adec80b325e2c4a6c828a39c8cc7bfa29b7aa04/music/Skizofonik_System.mp3)
  BWF coding history, UMID, BWF loudness and iXML production fields remain unexposed, as do
  original ID3v2 frames, the FLAC vendor string, MP4 and Ogg FLAC tags, codec profile, container,
  trim and interpreted ReplayGain/R128 facts.
  Sound plays `.m4a`, `.m4b`, and the default track of `.mka`. It also
  opens `.mkv` and `.webm` when their picture codec is unavailable, reports that codec,
  and keeps the playback position when switching sound tracks.
  [File Viewer Plus 7](https://fileviewerplus.com/support/audio_files) offers encoding and tag
  inspection with metadata export. Its [format list](https://fileviewerplus.com/file_types)
  includes M4A, AIFF and WMA.
- Next: read the bounded ID3v1 trailer as a fallback for missing ID3v2 fields and identify its
  source. Expose bounded RIFF `LIST/INFO` fields and BWF coding history using their original
  keys and provenance. Extend original-field inspection to ID3v2, then add AAC-in-M4A metadata
  alongside app.scope.viewers.009 and keep stream facts separate from descriptive tags.
- Done when: original tag keys/values and normalized common fields coexist, artwork is bounded
  and opens in Image, technical stream facts include provenance, suspicious or malformed metadata
  warns, and no tag is rewritten.
- Related: app.scope.viewers.006, app.scope.viewers.009

### app.scope.audio.009 — Explain audible trim and play compatible tracks gaplessly

- Tags: #feature #conformance #ui #audio
- Evidence: `SoundFile` uses audible frame zero. The MP3 reader applies its decoder delay and
  recognized encoder padding. The Ogg Opus reader passes through `OpusHead` pre-skip and caps
  the final indexed run at the Ogg granule position. On Jitsi's published French recording-start
  notification, Scope shows the correctly rounded 1.76-second audible duration. FFprobe exposes
  312 leading and 421 trailing frames removed from 85,440 coded frames at 48 kHz. Audacity shows
  the resulting 84,707 audible frames. Scope's Technical sheet omits these counts and their
  provenance. Playback continues to siblings without pre-queuing the next compatible track.
  [Published Ogg Opus notification](https://raw.githubusercontent.com/jitsi/jitsi-meet/44a47696f5904555130bcd196766518c8ae41d6e/sounds/recordingOn_fr.opus)
- Next: retain coded and audible counts plus trim provenance through Ogg indexing and expose
  the available fields in Technical. Validate both endpoints on published media and prebuffer
  compatible adjacent files for an optional gapless transition.
- Done when: delay/padding are visible and excluded according to declared policy, duration
  disagreements warn, gapless albums transition without duplicate/missing samples, and seek uses the
  same logical timeline.

### app.scope.audio.010 — Output device, format conversion, and device loss are invisible

- Tags: #feature #robustness #ui #audio
- Evidence: the viewer acquires the default engine or disables playback. It cannot select a device,
  show negotiated sample format/latency, follow default-device changes, or recover from removal;
  the engine gaps are already std.audio.004, std.audio.005, and std.audio.006.
- Next: design the viewer selector/status around those engine APIs and retain waveform-only
  inspection when output is unavailable.
- Done when: available outputs and active format/latency are shown, a selected or default device
  can be changed, loss has an actionable state and recovery, and analysis never depends on output.
- Related: std.audio.004, std.audio.005, std.audio.006

### app.scope.audio.011 — Audio selections cannot be copied or exported with exact provenance

- Tags: #feature #ui #audio
- Evidence: there is no Copy Samples, Save Selection, raw-packet extraction, or waveform/spectrogram
  image export. A viewer user cannot carry a suspicious interval into another tool.
- Next: stream the selected decoded frames to a lossless WAV export and copy a bounded sample table,
  then add raw extraction only where container packet boundaries are known.
- Done when: output states source range, sample rate, channel map, sample format, conversions,
  and decoder; selection export is cancellable; clipping is never introduced silently; and source
  media remains unchanged.

### app.scope.audio.012 — Audition track and album gain with clipping control

- Tags: #feature #ui #audio
- Evidence: the Sound transport applies volume and mute to its voice. File loudness is measured
  for display, and `SoundTags` does not supply track/album gain. [mpv](https://github.com/mpv-player/mpv/blob/master/DOCS/man/options.rst)
  supports track and album ReplayGain, preamp, clipping control and missing-tag fallback.
- Next: add an opt-in gain stage for supported ReplayGain and R128 tags with named input and
  limiter policy. Keep file measurement on the source signal.
- Done when: equivalent tracks audition at the requested gain policy, album mode retains
  inter-track differences, missing or malformed tags explain the chosen behavior, and the applied
  gain and any clipping protection are visible and reversible.
- Related: app.scope.audio.007, app.scope.audio.008, app.scope.audio.009

### app.scope.audio.013 — Probe aligned recordings and move annotations between time axes

- Tags: #feature #ui #audio
- Evidence: a shared media scene already has relative alignment, a common waveform axis and solo
  monitoring. It has no numeric recording offset editor, paired value probe, or shared annotation
  interchange.
  [Sonic Visualiser](https://github.com/sonic-visualiser/sonic-visualiser#readme) aligns listening
  with annotation layers and imports or exports time-point and region records.
- Next: add a paired time and value probe to the existing shared axis, then support a bounded
  marker/range overlay in those coordinates.
- Done when: the applied offset can be entered directly and the probe shows both source addresses
  at a shared position. Recording annotations import or export with their timebase and offset.
  Durations outside either recording remain visible as gaps.
- Related: app.scope.audio.002, app.scope.audio.003, app.scope.audio.004

### app.scope.audio.014 — Transcribe a recording into a timed transcript

- Tags: #feature #ui #i18n #audio
- Evidence: the sound viewer shows the waveform, tags and markers, but no text of what is said.
- Next: transcribe the decoded sound with std.neural.010 on request, show the segments beside the
  waveform, and let a segment select its interval and seek playback. Register
  `scope.audio.transcribe`.
- Done when: a spoken recording gains a transcript whose segments follow playback, copying keeps
  timestamps, it can be saved as SRT or plain text, and a missing speech model is reported with
  the way to install one.
- Related: std.neural.010, app.scope.040, app.scope.search.007
