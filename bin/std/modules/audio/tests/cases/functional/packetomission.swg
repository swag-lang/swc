#global private

using Core, Core.Errors

// Decodes the audible part of a packet sound.
func decodeAll(sound: *const SoundFile, firstFrame = 0_u64)->Array!{s16}
{
    var result: #returntype
    result.resize((sound.sampleFrameCount() - firstFrame) * sound.channelCount)
    expect sound.decodePcm16(firstFrame, result.toSlice())
    return result
}

// Playback after a seek gives the same samples as decoding the whole sound.
func requirePlayback(sound: *const SoundFile, expected: *const Array!{s16}, firstFrame: u64)
{
    let voice = expect Voice.create(sound)
    defer voice.destroy()
    expect voice.seekSampleFrame(firstFrame)
    var at = firstFrame * sound.channelCount
    while at < expected.count
    {
        let decoded = expect voice.readBuffer()
        let samples = Swag.makeSlice(cast([*] const s16, unwrap decoded.buffer), decoded.size / 2)
        Swag.require(samples.count != 0 and samples.count <= expected.count - at)
        Swag.require(Slice.equals(samples, expected.toSlice()[at until at + samples.count]))
        at += samples.count
    }
}

// Leaves samples out of some packets of a sound, and requires the others to stay the same.
//
// `seeksExactly` tells that the codec needs no more than the packet before a seek target to give
// the samples of uninterrupted decoding.
func requireOmissions(name: string, seeksExactly: bool)
{
    let whole    = expect SoundFile.load(audioGetTestFixturePath(name))
    let pcm      = decodeAll(ref whole)
    let channels = whole.channelCount
    var packets:    Array!{SoundPacket}
    var expected:   Array!{s16}
    var frames, at: u64
    for source, index in whole.packets
    {
        var packet: SoundPacket = source
        switch index % 8
        {
        case 2:
            packet.omittedBefore = 100

        case 4:
            packet.omittedAfter = 70

        case 5:
            packet.omittedAfter = packet.sampleFrameCount

        case 7:
            packet.omittedBefore = 33
            packet.omittedAfter  = 50
        }

        packet.sampleFrameCount -= packet.omittedBefore + packet.omittedAfter

        // Only the part of the packet the original sound lets hear.
        let first = Math.max(at + packet.omittedBefore, whole.leadingTrim)
        let end   = Math.min(at + packet.omittedBefore + packet.sampleFrameCount, whole.leadingTrim + whole.frameCount)
        if first < end
        {
            expected.add(pcm.toSlice()[(first - whole.leadingTrim) * channels until (end - whole.leadingTrim) * channels])
        }

        at     += source.sampleFrameCount
        frames += packet.sampleFrameCount
        packets.add(packet)

        // Silence between two packets does not come between their overlapping halves.
        if index % 8 == 6
        {
            packets.add({sampleFrameCount: 500})
            expected.resize(expected.count + 500 * channels)
            frames += 500
        }
    }

    // The priming ends in the first two packets, which are whole.
    let options = PacketStreamOptions{leadingTrimFrames: whole.leadingTrim, speakerMask: whole.waveSpeakerMask}
    let sound   = expect SoundFile.openPacketStream(audioGetTestFixturePath(name), whole.encoding, whole.sampleRate, channels, frames, packets.toSlice(), whole.decoderConfig.toSlice(), options)
    let decoded = decodeAll(ref sound)
    Swag.require(decoded.count >= expected.count)
    Swag.require(Slice.equals(decoded.toSlice()[until expected.count], expected.toSlice()))
    for first in [1_u64, 1300, 2500, 5000] where first < sound.sampleFrameCount()
    {
        let part = decodeAll(ref sound, first)
        Swag.require(Slice.equals(part.toSlice(), decoded.toSlice()[first * channels until decoded.count]))
        if seeksExactly
        {
            requirePlayback(ref sound, ref decoded, first)
        }
    }

    requirePlayback(ref sound, ref decoded, 0)
}

// Every codec decodes its packets whole, on each of its paths, and the omitted samples go away.
#test
{
    discard expect createNoSoundEngine()
    defer destroyEngine()
    for name in ["aac-lc-stereo-44100.aac", "dts-stereo-44100.dts", "flac-stereo-44100.flac", "ffmpeg-latm-stereo-32000.latm"]
    {
        requireOmissions(name, seeksExactly: true)
    }

    // MP3 borrows bits from earlier packets, and Dolby sound draws its noise from a running generator.
    for name in ["mp3-stereo-44100.mp3", "ac3-5.1-48000.ac3", "eac3-stereo-48000.eac3"]
    {
        requireOmissions(name, seeksExactly: false)
    }
}
