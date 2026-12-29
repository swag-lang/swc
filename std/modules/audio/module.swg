#global #[Swag.StrictSafety]
/*
Audio streams decoded sound through a process-wide audio engine. It loads PCM, floating-point,
G.711 A-law and mu-law, and ADPCM WAVE, also past 4 GiB as RF64,
and the AC-3 or DTS frames that a PCM WAVE file can hold in place of samples. It also reads `.aiff`, `.caf`, `.flac`, `.mp3`, `.mp2`, `.aac`, `.latm`, `.loas`,
`.ac3`, `.eac3`, `.dts`, `.dtshd`, `.ogg`, `.oga`, `.opus`, `.wv`, `.ape`, `.mka`, `.m4a`, and `.m4b` files directly.
The Ogg reader plays Vorbis, Opus, and FLAC. The Core Audio one plays PCM, AAC, ALAC, FLAC, IMA ADPCM, Opus, Dolby and
MPEG Layers II and III. A Matroska sound file plays its default track. An MP4 one
plays its first enabled PCM, G.711, ADPCM, AAC, ALAC, FLAC, Opus, Vorbis, AC-3, E-AC-3, DTS or MPEG track, from tables or fragments.
Uncompressed channels that an MP4, QuickTime or Core Audio file stores in another order come out in the order of WAVE.
[[Audio.SoundFile.tryDetectFormat]] identifies a supported sound format from a bounded prefix.
Container readers can expose indexed AAC-LC, HE-AAC, AC-3, E-AC-3, DTS, FLAC, ALAC, MPEG Layers II and III, WavPack,
QuickTime IMA ADPCM, DVD, AES3 and planar linear PCM, Vorbis, and Opus access units without copying their media payload,
or scattered chunks of any fixed-width encoding: integer and floating-point PCM in both byte orders, and G.711. Opening a packet
format walks its frame headers and the audio stays on disk. The compressed decoders are
implemented in Swag and add no platform codec dependency.

HE-AAC sound decodes with its band replication and parametric stereo, at the rate and the channels that
these produce. [[Audio.aacFormat]] tells both from a decoder configuration and the first packets.

DTS-HD Master Audio plays the lossless sound of its extension substreams, with or without a Core. Without it, a Core
plays with the channels, the finer samples and the higher bands that its lossy extensions add. DTS Express is not
supported.

Every sound decodes to PCM16 with [[Audio.SoundFile.decodePcm16]], or to Float32 with [[Audio.SoundFile.decodeFloat32]],
which holds every sample of up to 24 bits exactly. Voices play the precision that a sound has.

The high-level API revolves around three objects: [[Audio.SoundFile]] describes
decoded or streamable source data, [[Audio.Voice]] controls one playback
instance, and [[Audio.Bus]] groups voices for shared volume and routing. The
default Windows backend is XAudio2; Linux uses FAudio through the SDL audio device driver.
[[Audio.Wav.Writer]] writes mono or stereo recordings of 16-bit or 24-bit PCM in bounded memory, updates a
playable file prefix on every flush, fills silence gaps, and can resume from that prefix after an
interruption. A recording that passes 4 GiB becomes an RF64 file.
[[Audio.Flac.Writer]] compresses recordings of 16-bit or 24-bit samples into resumable native FLAC files.
[[Audio.SoundMarkers.read]] gives the cue points and the loops of WAVE, AIFF and Core Audio files,
and [[Audio.Voice.setLoopRange]] repeats such a loop without a gap.
[[Audio.Voice.continueWith]] moves a voice to a later index of a recording that is indexed in parts, without a gap.
[[Audio.SoundFile.fromSource]] makes a sound of samples computed while they play, through
[[Audio.ISampleSource]]. [[Audio.Midi.Synthesizer]] is a small General MIDI synthesizer without a
sound bank, and [[Audio.Midi.SequencePlayer]] plays timed MIDI messages through it.
[[Audio.Resampler]] converts streaming PCM between sample rates and adjusts its ratio for clock drift.
[[Audio.Aac.Encoder]] encodes mono or stereo PCM16 to AAC-LC packets in full or voice bandwidth.
[[Audio.Aac.StreamEncoder]] buffers arbitrary PCM16 chunks into packets and reports the 1024-frame priming delay.
[[Audio.Aac.SilenceEncoder]] supplies AAC-LC silence packets during a lost capture source.
[[Audio.CaptureQueue]] transfers timestamped PCM blocks from a capture backend in bounded memory,
reporting gaps, overflows, and source restoration.
[[Audio.CapturePcmFeeder]] converts native PCM16, float32, and silent packets into that queue.
[[Audio.CaptureResampledFeeder]] converts 8-192 kHz input to a 44.1/48 kHz recording clock and
adjusts its resampler from the device's timestamped sample positions.
On Windows, `CaptureMicrophone` opens the default input and `CaptureOutputLoopback` reads the
system output mix through native shared-mode WASAPI; device execution still needs validation
on a Windows machine. The loopback path emits bounded silence when the output is inactive.
[[Audio.CaptureAacTrack]] turns those blocks and missing intervals into timestamped AAC-LC packets
with bounded memory and reports encoder priming for a container timeline.
[[Audio.CaptureClockDrift]] measures a source's sample-clock drift from raw frame positions and
monotonic timestamps, then applies its estimate to a streaming resampler.
[[Audio.CaptureRecovery]] schedules device reopen attempts while preserving an outage as a sample gap.
Linux requires `libFAudio.so.0` and its SDL dependencies; device acquisition failures are reported.
The Linux backend accepts one through eight source or bus channels, including mono/stereo
conversion and multiple or nested bus routes. Source sample rates range from 1000 to 200000 Hz,
and frequency ratios from 1/1024 through 2. Values outside these ranges fail explicitly.
[[Audio.DriverKind.NoSound]] provides the
same lifecycle without opening an audio device.

Create the engine before creating voices or buses. Destroying the engine stops
and releases any remaining playback objects. A fire-and-forget voice created by
[[Audio.Voice.play]] destroys itself at the end of playback.

```swag
#import("audio")

using Audio

try createEngine()
defer destroyEngine()

let sound = try SoundFile.load("assets/notify.wav")
try Voice.play(ref sound)
```

Voices provide sample-frame seeking and an output-device playback cursor suitable for an
audio-master video clock. Failures use normal Swag error propagation; unsupported containers and
encodings fail instead of being guessed.
*/

#import("core")
#static if #os == Swag.TargetOs.Windows
{
    #import("win32")
}

#run
{
    let itf = Swag.compiler()
    let cfg = unwrap itf.getBuildCfg()
    cfg.moduleVersion   = #swcversion
    cfg.moduleRevision  = #swcrevision
    cfg.moduleBuildNum  = #swcbuildnum
    cfg.moduleNamespace = "Audio"
    cfg.backendKind     = .SharedLibrary
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/std/modules/audio"

    cfg.genDoc.kind         = .Api
    cfg.genDoc.banner       = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName   = "std.audio"
    cfg.genDoc.titleContent = "Audio"
    cfg.genDoc.titleToc     = "Audio documentation"
    cfg.genDoc.icon         = "favicon.svg"
    cfg.genDoc.css          = "css/style.css"
}
