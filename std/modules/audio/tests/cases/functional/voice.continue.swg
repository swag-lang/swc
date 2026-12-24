using Core

// Returns the packets of `sound` from `first` until `end` as a sound of its own, on the same timeline.
private func partOf(sound: *const SoundFile, first, end: u64, prefix: [..] const u8 = [])->SoundFile
{
    let packets = sound.packets.toSlice()[first until end]
    var options: PacketStreamOptions
    options.leadingTrimFrames    = first ? 0 : sound.leadingTrim
    options.trailingTrimFrames   = end == sound.packets.count ? sound.trailingTrim : 0
    options.speakerMask          = sound.waveSpeakerMask
    options.timelineStartSeconds = first ? (cast(f64, sound.packetStarts[first]) - cast(f64, sound.leadingTrim)) / sound.sampleRate : 0
    options.packetPrefix         = prefix
    if not sound.usesPacketCodec()
    {
        return expect SoundFile.openPcmPacketStream(sound.path.toString(), sound.encoding, sound.sampleRate, sound.channelCount, packets, options)
    }

    var frames: u64
    for packet in packets
    {
        frames += packet.sampleFrameCount
    }

    return expect SoundFile.openPacketStream(sound.path.toString(),
                                             sound.encoding,
                                             sound.sampleRate,
                                             sound.channelCount,
                                             frames,
                                             packets,
                                             sound.decoderConfig.toSlice(),
                                             options)
}

// Gives the next buffer of the voice to its silent device and checks it against `whole`. Returns the frames it has.
private func playBuffer(voice: *Voice, whole: [..] const f32, first: u64)->u64
{
    let {buffer, size} = expect voice.readBuffer()
    if not size
    {
        return 0
    }

    let samples = audioVoiceSamples(voice, buffer, size)
    let start   = first * voice.file!.channelCount
    Swag.require(Slice.equals(samples.toSlice(), whole[start until start + samples.count]), Format.toString("at frame %", first))
    let frames = samples.count / voice.file.channelCount
    cast(*NoSoundVoice, unwrap voice.handle).samplesPlayed += frames
    return frames
}

// Plays `sound` in three parts that overlap, and checks that nothing is lost, repeated or decoded otherwise.
private func requireSeamless(sound: *const SoundFile, prefix: [..] const u8 = [])
{
    let whole = expect audioDecodeSoundFloat32(sound)
    let count = sound.packets.count
    Swag.require(count >= 8, Format.toString("% packets in %", count, sound.path))

    // The table of the whole sound comes last, as when a film is indexed to its end.
    let parts = [partOf(sound, 0, count * 5 / 8, prefix), partOf(sound, count / 8, count * 7 / 8, prefix), partOf(sound, 0, count, prefix)]
    let voice = expect Voice.create(ref parts[0])
    defer voice.destroy()
    expect voice.play()

    var played: u64
    var part:   u64
    while true
    {
        let frames = playBuffer(voice, whole.toSlice(), played)
        if not frames
        {
            break
        }

        played += frames
        if part < 2 and played * (part ? 8 : 4) >= sound.frameCount * (part ? 5 : 1)
        {
            part += 1
            expect voice.continueWith(ref parts[part])
            let seconds = parts[part].timelineStartSeconds() + voice.playbackPositionSeconds()
            Swag.require(voice.file == ref parts[part] and voice.isPlaying())
            Swag.require(Math.abs(seconds * sound.sampleRate - cast(f64, played)) < 1)
        }
    }

    Swag.require(part == 2 and played == sound.frameCount)
}

// A voice goes from one index of a recording to the next with the samples that uninterrupted decoding gives.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    for name in ["flac-stereo-44100.mka", "opus-stereo-48000.mka", "aac-lc-stereo-44100.aac", "vorbis-stereo-44100.m4a",
                 "mp3-stereo-44100.mp3", "ac3-5.1-48000.ac3", "eac3-stereo-48000.eac3", "he-aac-v1-stereo-44100.aac"]
    {
        var sound = expect SoundFile.load(audioGetTestFixturePath(name), preloadData: false)
        requireSeamless(ref sound)
    }
}

// Samples stored without a codec go on the same way, from the middle of a packet too.
#test
{
    const Frames       = 40_000_u64
    const PacketFrames = 3_000_u32
    var samples: Array!{s16}
    for frame in Frames
    {
        samples.add(cast(s16, cast(s64, frame) - 20_000))
    }

    let path = audioTempPath("voice-continue", "pcm")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, Swag.makeSlice(cast([*] const u8, samples.storage()), samples.count * #sizeof(s16)))
    var packets: Array!{SoundPacket}
    var first:   u64
    while first < Frames
    {
        let frames = cast(u32, Math.min(cast(u64, PacketFrames), Frames - first))
        packets.add({first * 2, frames * 2, frames})
        first += frames
    }

    discard expect createNoSoundEngine()
    defer destroyEngine()
    var sound = expect SoundFile.openPcmPacketStream(path, .Pcm16, 8_000, 1, packets.toSlice())
    requireSeamless(ref sound)
}

// The parts of a sound whose packets lost their common first bytes number the restored ones differently.
#test
{
    var sound  = expect SoundFile.load(audioGetTestFixturePath("flac-stereo-44100.mka"), preloadData: false)
    var stored = expect sound.openSource(.Read)
    var bytes: Array!{u8}
    var cut:   Array!{SoundPacket}
    const Prefix: [2] u8 = [0xFF, 0xF8]
    for packet in sound.packets
    {
        var payload: Array!{u8}
        payload.resize(packet.byteSize)
        expect stored.seek(packet.sourceOffset)
        expect stored.readExact(payload.toSlice())
        Swag.require(payload[0] == Prefix[0] and payload[1] == Prefix[1])
        var short: SoundPacket = packet
        short.sourceOffset = bytes.count
        short.byteSize     -= 2
        cut.add(short)
        bytes.add(payload.toSlice()[2 until])
    }

    let path = audioTempPath("voice-continue-prefix", "bin")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())
    discard expect createNoSoundEngine()
    defer destroyEngine()

    var options: PacketStreamOptions
    options.packetPrefix = Prefix
    var whole = expect SoundFile.openPacketStream(path, .Flac, sound.sampleRate, sound.channelCount, sound.frameCount, cut.toSlice(), sound.decoderConfig.toSlice(), options)
    var plain = whole
    plain.packets  = cut
    plain.restored = {}
    var early   = partOf(ref plain, 0, cut.count / 2, Prefix)
    var later   = partOf(ref plain, 2, cut.count, Prefix)
    let samples = expect audioDecodeSoundFloat32(ref whole)
    let voice   = expect Voice.create(ref early)
    defer voice.destroy()
    expect voice.play()
    var played = playBuffer(voice, samples.toSlice(), 0)
    while voice.streamPacketIdx < 4
    {
        played += playBuffer(voice, samples.toSlice(), played)
    }

    expect voice.continueWith(ref later)
    while played < whole.frameCount
    {
        let frames = playBuffer(voice, samples.toSlice(), played)
        Swag.require(frames != 0)
        played += frames
    }
}

// A sound that does not hold what comes next leaves the voice as it was.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    var sound   = expect SoundFile.load(audioGetTestFixturePath("flac-stereo-44100.mka"), preloadData: false)
    var other   = expect SoundFile.load(audioGetTestFixturePath("opus-stereo-48000.mka"), preloadData: false)
    let samples = expect audioDecodeSoundFloat32(ref sound)
    let count   = sound.packets.count
    var early   = partOf(ref sound, 0, count / 2)
    var later   = partOf(ref sound, count / 2 + 1, count)
    let voice   = expect Voice.create(ref early)
    defer voice.destroy()
    expect voice.play()
    var played = playBuffer(voice, samples.toSlice(), 0)
    requireError(try voice.continueWith(ref later), Errors.BadParameterError)
    requireError(try voice.continueWith(ref other), Errors.BadParameterError)
    Swag.require(voice.file == ref early and voice.playbackSampleFrame() == played)

    expect voice.setLoopRange(0, 10)
    requireError(try voice.continueWith(ref sound), Errors.BadParameterError)
    expect voice.clearLoopRange()
    expect voice.seekSampleFrame(played)

    // The packet is there, but not the frame that the output still plays.
    played += playBuffer(voice, samples.toSlice(), played)
    var ahead  = partOf(ref sound, voice.nextPacket(), count)
    let device = cast(*NoSoundVoice, unwrap voice.handle)
    device.samplesPlayed -= 1
    requireError(try voice.continueWith(ref ahead), Errors.BadParameterError)
    device.samplesPlayed += 1

    while true
    {
        let frames = playBuffer(voice, samples.toSlice(), played)
        if not frames
        {
            break
        }

        played += frames
    }

    Swag.require(played == early.frameCount)

    // The driver closes a voice that ran out, which then starts from the beginning.
    voice.closeBuffer()
    requireError(try voice.continueWith(ref sound), Errors.BadParameterError)
}
