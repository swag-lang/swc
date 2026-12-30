#global #[Swag.StrictSafety]

#global private

using Swag, Core

// A recording of another shape ends the sound before it, and so does one that is damaged or cut in
// its headers. Bytes that are no page do not make the sound incomplete.
#test
{
    let path = chainPath("ogg")
    defer discard catch File.delete(path)
    let originalPath = audioGetTestFixturePath("vorbis-stereo-44100.ogg")
    let alone        = expect SoundFile.load(originalPath)
    for name in ["vorbis-quad-48000.ogg", "flac-stereo-44100.oga", "vorbis-mono-48000.ogg"]
    {
        expect writeChain(["vorbis-stereo-44100.ogg", name], path)
        let sound = expect SoundFile.load(path, preloadData: false)
        Swag.require(sound.isIncomplete() and not sound.links().count, name)
        Swag.require(sound.sampleFrameCount() == alone.sampleFrameCount(), name)
    }

    var bytes = expect File.readAllBytes(audioGetTestFixturePath("vorbis-stereo-44100.ogg"))
    let whole = bytes.count
    bytes.add((expect File.readAllBytes(audioGetTestFixturePath("vorbis-stereo-44100.ogg"))).toSlice())
    expect File.writeAllBytes(path, bytes[until whole + 100])
    let cut = expect SoundFile.load(path)
    Swag.require(cut.isIncomplete() and cut.sampleFrameCount() == alone.sampleFrameCount())

    bytes[whole + 70] ^= 0xFF
    expect File.writeAllBytes(path, bytes.toSlice())
    let damaged = expect SoundFile.load(path)
    Swag.require(damaged.isIncomplete() and damaged.sampleFrameCount() == alone.sampleFrameCount())

    bytes.resize(whole)
    bytes.add(cast([..] const u8, "TAG and other bytes that follow the sound"))
    expect File.writeAllBytes(path, bytes.toSlice())
    let trailed = expect SoundFile.load(path)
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
