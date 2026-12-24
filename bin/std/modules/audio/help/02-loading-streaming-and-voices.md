# Loading, streaming, and voices

[[Audio.SoundFile.load]] always reads and validates the file header. With the
default `preloadData: true`, it also keeps the payload of a PCM, float, or G.711 WAVE file
or of an AIFF or Core Audio file in memory. Pass `preloadData: false` for long sounds that
should be read from disk while they play. Packet formats, including ADPCM WAVE, are always
indexed and streamed.

AIFF supports signed PCM of up to 32 bits. A width that is not a whole number of bytes fills the
high bits of the next one. AIFF-C adds little-endian PCM, unsigned bytes, Float32, Float64, and G.711.
An MP4 sound file (`.m4a`, `.m4b`) plays its first enabled track of PCM, G.711, ADPCM, AAC, ALAC, FLAC, Opus, Vorbis,
AC-3, E-AC-3, DTS or MPEG layers. A Core Audio file (`.caf`) holds the same samples, or packets of AAC, ALAC, FLAC, IMA ADPCM, Opus, AC-3, E-AC-3 or MPEG layers.
[[Audio.SoundFile.readPayload]] returns the source byte order. [[Audio.SoundFile.decodePcm16]]
converts the source samples to interleaved PCM16.

An MP4, QuickTime or Core Audio file can state where its channels are. Uncompressed channels stored in another order
than that of WAVE are put in WAVE order on every read, payload included. A layout that WAVE positions cannot
express keeps its order: [[Audio.SoundFile.hasUnmappedLayout]] reports it, and the speaker mask is zero.

Converting a Float64 WAVE sample to PCM16 scales it by 32,768, truncates toward zero,
and saturates to the signed 16-bit range. NaN samples produce silence.

[[Audio.SoundFile.decodeFloat32]] keeps the precision of the source instead. Integer samples of up to 24 bits are
exact, floating-point ones keep their value, and a lossy codec gives the samples it computes, before they are cut to
16 bits and saturate. [[Audio.SoundFile.preciseEncoding]] tells which of the two outputs a sound needs, and voices
play it in that one. PCM16 is enough for a sound of 16 bits, and faster to decode when the sound is long.

AC-3 and E-AC-3 sound is decoded with its full dynamic range, at the level that it was coded with. The dynamic range
control words and the dialogue level that a stream can carry are not applied. A decoder that applies them, as FFmpeg
does by default with the first, gives other levels in quiet and loud passages.

```swag
let master = try Audio.SoundFile.load("assets/master.flac", preloadData: false)
if master.preciseEncoding() == .Float32
{
    var second: Array!{f32}
    second.resize(cast(u64, master.sampleRateHz()) * master.numChannels())
    try master.decodeFloat32(0, second.toSlice())
}
```

```swag
let music = try Audio.SoundFile.load("assets/music.wav", preloadData: false)
let voice = try Audio.Voice.create(ref music)
defer voice.destroy()

try voice.setVolume(0.35)
try voice.play(.Loop)
```

The [[Audio.SoundFile]] must outlive every [[Audio.Voice]] created from it.
Streaming voices also keep the source path and open the file on demand.

Container modules can create indexed packet streams with
[[Audio.SoundFile.openPacketStream]]. AC-3 supports one
to six channels; AAC-LC, E-AC-3, DTS and Vorbis support up to eight and Opus one or two. All of them decode to interleaved
PCM16 or Float32 in the module's native Swag codecs. `leadingTrimFrames` removes codec priming from the public timeline, so frame
zero and a seek to frame zero begin at the first audible sample.

[[Audio.SoundFile.readPayload]] reads an owned, bounded range without changing a
voice's streaming position. It is suitable for background analysis such as a
waveform: walk the payload in small blocks and publish partial results while the
voice remains free to start immediately.

[[Audio.SoundFile.fromSource]] makes a sound without a file: an [[Audio.ISampleSource]] computes its
samples from any frame a voice asks for, on the audio update path. [[Audio.Midi.SequencePlayer]] is
such a source. The source must outlive the sound and its voices, and the sound has no payload to read.

Use [[Audio.Voice.pause]] to preserve the current playback position and
[[Audio.Voice.play]] to resume. [[Audio.Voice.stop]] ends the current playback
and rewinds it to the beginning;
when [[Audio.VoicePlayFlags.DestroyOnStop]] is active it also schedules the
voice for destruction.

Volume methods without a suffix use a linear gain from `0` to `1`. The `Db`
variants use decibels, where `0 dB` is unity gain and `-100 dB` maps to silence.
Pitch control is expressed as a finite, positive frequency ratio and requires
[[Audio.VoiceCreateFlags.PitchControl]] when the voice is created.

[[Audio.Voice.setPan]] places mono playback between the left and right speakers
with equal-power gains. For stereo playback it balances the left and right
channels. Pan ranges from `-1` (left) through `0` (center) to `1` (right); values
outside that range are clamped. Nonzero pan requires a mono or stereo source and
stereo output routes.
