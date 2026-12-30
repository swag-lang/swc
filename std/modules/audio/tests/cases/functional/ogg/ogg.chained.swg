#global private

using Swag, Core

func chainPath(extension: string)->String => audioRunTempPath("ogg-chained", extension)

// Writes the named fixtures one after the other as a chained file and opens it.
func openChain(names: [..] const string, extension: string)->SoundFile fail
{
    var bytes: Array!{u8}
    for name in names
    {
        bytes.add((try File.readAllBytes(audioGetTestFixturePath(name))).toSlice())
    }

    let path = chainPath(extension)
    try File.writeAllBytes(path, bytes.toSlice())
    return try SoundFile.load(path, preloadData: false)
}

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
        defer discard catch File.delete(chainPath(chain.extension))
        let chained = expect openChain([chain.first, chain.second, chain.first], chain.extension)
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

// A recording of another shape ends the sound before it, and so does one that is damaged or cut in
// its headers. Bytes that are no page do not make the sound incomplete.
#test
{
    defer discard catch File.delete(chainPath("ogg"))
    let alone = expect SoundFile.load(audioGetTestFixturePath("vorbis-stereo-44100.ogg"))
    for name in ["vorbis-quad-48000.ogg", "flac-stereo-44100.oga", "vorbis-mono-48000.ogg"]
    {
        let sound = expect openChain(["vorbis-stereo-44100.ogg", name], "ogg")
        Swag.require(sound.isIncomplete() and not sound.links().count, name)
        Swag.require(sound.sampleFrameCount() == alone.sampleFrameCount(), name)
    }

    var bytes = expect File.readAllBytes(audioGetTestFixturePath("vorbis-stereo-44100.ogg"))
    let whole = bytes.count
    bytes.add((expect File.readAllBytes(audioGetTestFixturePath("vorbis-stereo-44100.ogg"))).toSlice())
    expect File.writeAllBytes(chainPath("ogg"), bytes[until whole + 100])
    let cut = expect SoundFile.load(chainPath("ogg"))
    Swag.require(cut.isIncomplete() and cut.sampleFrameCount() == alone.sampleFrameCount())

    bytes[whole + 70] ^= 0xFF
    expect File.writeAllBytes(chainPath("ogg"), bytes.toSlice())
    let damaged = expect SoundFile.load(chainPath("ogg"))
    Swag.require(damaged.isIncomplete() and damaged.sampleFrameCount() == alone.sampleFrameCount())

    bytes.resize(whole)
    bytes.add(cast([..] const u8, "TAG and other bytes that follow the sound"))
    expect File.writeAllBytes(chainPath("ogg"), bytes.toSlice())
    let trailed = expect SoundFile.load(chainPath("ogg"))
    Swag.require(not trailed.isIncomplete() and trailed.sampleFrameCount() == alone.sampleFrameCount())
}

// Copies a fixture and gives it a title. Its comments are alone on its second page.
func addTitled(output: *Array!{u8}, fixture, title: string)
{
    let bytes = expect File.readAllBytes(audioGetTestFixturePath(fixture))
    let head  = expect Ogg.readPageHeader(bytes.toSlice(), 0)
    let at    = head.totalBytes()
    let old   = expect Ogg.readPageHeader(bytes.toSlice(), at)

    // An empty vendor, then one comment.
    let field = Format.toString("TITLE=%", title)
    var comments: Array!{u8}
    comments.add([0_u8, 0, 0, 0, 1, 0, 0, 0, cast(u8, field.count), 0, 0, 0])
    comments.add(cast([..] const u8, field.toString()))

    var packet: Array!{u8}
    if bytes[at + old.headerBytes] == 'O'
    {
        packet.add(cast([..] const u8, "OpusTags"))
    }
    else
    {
        packet.add([bytes[at + old.headerBytes], 0, 0, cast(u8, comments.count)])
    }

    packet.add(comments.toSlice())
    let start = output.count + at
    output.add(bytes[until at + Ogg.PageHeaderSize])
    output[start + 26] = 1
    output.add(cast(u8, packet.count))
    output.add(packet.toSlice())
    for index in 4_u32
    {
        output[start + 22 + index] = 0
    }

    let checksum = Ogg.pageChecksum(output.toSlice()[start to])
    for index in 4_u32
    {
        output[start + 22 + index] = cast(u8, (checksum >> cast(u32, index * 8)) & 0xFF)
    }

    output.add(bytes[at + old.totalBytes() until])
}

// Each recording of a chained file has its own tags, and the file gives those of the first.
#test
{
    for fixture in ["opus-mono-silk.opus", "flac-stereo-44100.oga"]
    {
        let extension = Path.extension(fixture)![1 to]
        let path      = chainPath(extension)
        defer discard catch File.delete(path)
        var bytes: Array!{u8}
        addTitled(ref bytes, fixture, "First recording")
        addTitled(ref bytes, fixture, "Second recording")
        expect File.writeAllBytes(path, bytes.toSlice())

        let sound = expect SoundFile.load(path)
        let links = sound.links()
        Swag.require(links.count == 2 and SoundTags.read(path).title == "First recording", fixture)
        Swag.require(links[0].readTags().title == "First recording", fixture)
        Swag.require(links[1].readTags().title == "Second recording", fixture)
    }
}
