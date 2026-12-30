#global private

using Swag, Core

// Requires the next buffers of `voice` to hold the sound from `frame` to its end.
func requireHeard(voice: *Voice, wanted: [..] const s16, frame, channels: u64, name: string)
{
    var at = frame * channels
    while at < wanted.count
    {
        let decoded = expect voice.readBuffer()
        let count   = decoded.size / #sizeof(s16)
        Swag.require(decoded.buffer != null and count != 0 and count <= wanted.count - at, name)
        let samples = cast([*] const s16, decoded.buffer)
        Swag.require(Slice.equals(samples[until count], wanted[at until at + count]), name)
        at += count
    }
}

// A chained file plays every recording as it plays alone, from its start, over a range and after a
// seek into any of them. Their setups differ, so one decoder cannot serve them all.
#test
{
    destroyEngine()
    discard expect createNoSoundEngine()
    defer destroyEngine()

    let chains: [..] const struct {first, second, extension: string} = [
        {first: "vorbis-stereo-44100.ogg", second: "vorbis-transient-44100.ogg", extension: "ogg"},
        {first: "opus-mono-silk.opus",     second: "opus-mono-celt-48000.opus",  extension: "opus"},
        {first: "flac-stereo-44100.oga",   second: "flac-stereo-44100.oga",      extension: "oga"}]

    for chain in chains
    {
        let path = chainPath(chain.extension)
        defer discard catch File.delete(path)
        expect writeChain([chain.first, chain.second, chain.first], path)
        let chained = expect SoundFile.load(path, preloadData: false)
        let first   = expect SoundFile.load(audioGetTestFixturePath(chain.first))
        let second  = expect SoundFile.load(audioGetTestFixturePath(chain.second))
        Swag.require(not first.links().count and not chained.isIncomplete(), chain.first)

        let links = chained.links()
        Swag.require(links.count == 3, chain.first)
        Swag.require(links[0].firstFrame == 0 and links[0].frameCount == first.sampleFrameCount(), chain.first)
        Swag.require(links[1].firstFrame == links[0].frameCount and links[1].frameCount == second.sampleFrameCount(), chain.first)
        Swag.require(links[2].firstFrame == links[1].firstFrame + links[1].frameCount, chain.first)
        Swag.require(chained.sampleFrameCount() == links[2].firstFrame + first.sampleFrameCount(), chain.first)

        var wanted    = expect audioDecodeSoundPcm16(ref first)
        let firstPcm  = expect audioDecodeSoundPcm16(ref first)
        let secondPcm = expect audioDecodeSoundPcm16(ref second)
        wanted.add(secondPcm.toSlice())
        wanted.add(firstPcm.toSlice())
        let pcm = expect audioDecodeSoundPcm16(ref chained)
        Swag.require(Slice.equals(pcm.toSlice(), wanted.toSlice()), chain.first)

        // A range over all of the second recording and a part of its neighbors.
        let channels = cast(u64, chained.numChannels())
        let begin    = links[1].firstFrame - 100
        let end      = links[2].firstFrame + 100
        var range: Array!{s16}
        expect chained.decodePcm16(begin, end - begin, func|ref range|(samples)
        {
            range.add(samples)
            return true
        })
        Swag.require(Slice.equals(range.toSlice(), wanted[begin * channels until end * channels]), chain.first)

        let voice = expect audioCreatePcm16Voice(ref chained)
        defer voice.destroy()
        requireHeard(voice, wanted.toSlice(), 0, channels, chain.first)
        for link in links
        {
            expect voice.seekSampleFrame(link.firstFrame)
            requireHeard(voice, wanted.toSlice(), link.firstFrame, channels, chain.first)
        }
    }
}
