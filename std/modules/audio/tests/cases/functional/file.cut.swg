#global #[Swag.StrictSafety]
#global private

using Swag, Core

// Writes `bytes` as a file of the given extension and opens it.
func openBytes(bytes: [..] const u8, extension: string)->SoundFile fail
{
    let path = audioRunTempPath("file-cut", extension)
    try File.writeAllBytes(path, bytes)
    return try SoundFile.load(path, preloadData: false)
}

func closeBytes(extension: string)
{
    discard catch File.delete(audioRunTempPath("file-cut", extension))
}

// Requires `cut` to play the first frames of `whole`, and nothing else.
func requirePrefix(cut, whole: *const SoundFile, frames: u64, name: string)
{
    Swag.require(cut.isIncomplete() and not whole.isIncomplete(), name)
    Swag.require(cut.sampleFrameCount() == frames, name)

    let pcm      = expect audioDecodeSoundPcm16(cut)
    let expected = expect audioDecodeSoundPcm16(whole)
    Swag.require(Slice.equals(pcm.toSlice(), expected.toSlice()[until frames * whole.numChannels()]), name)
}

// Every format plays its complete packets or sample frames before the end of a file that is cut, and
// refuses one that ends before the first of them.
#test
{
    let sounds: [..] const struct {name: string, lost: u64} = [
        {name: "pcm16-stereo.wav",               lost: 1},
        {name: "pcm24-extensible-stereo.wav",    lost: 1},
        {name: "wav-g711-alaw.wav",              lost: 1},
        {name: "adpcm-ima-stereo-44100.wav",     lost: 0},
        {name: "adpcm-ms-mono-8000.wav",         lost: 0},
        {name: "flac-stereo-44100.flac",         lost: 0},
        {name: "mp3-mono-22050.mp3",             lost: 576},
        {name: "mp2-stereo-44100.mp2",           lost: 1152},
        {name: "aac-lc-stereo-44100.aac",        lost: 1024},
        {name: "ffmpeg-latm-stereo-32000.latm",  lost: 1024},
        {name: "ac3-5.1-48000.ac3",              lost: 1536},
        {name: "eac3-5.1-48000.eac3",            lost: 1536},
        {name: "dts-stereo-44100.dts",           lost: 512},
        {name: "vorbis-quad-48000.ogg",          lost: 16_003 - 13_248},
        {name: "vorbis-6.1-continued-48000.ogg", lost: 16_003 - 15_296},
        {name: "opus-mono-celt-48000.opus",      lost: 312},
        {name: "wavpack-stereo-44100.wv",        lost: 3000},
        {name: "ape-normal-stereo-44100.ape",    lost: 12_000 - 10_006}]

    for sound in sounds
    {
        let path      = audioGetTestFixturePath(sound.name)
        let extension = Path.extension(path)![1 to]
        let whole     = expect SoundFile.load(path, preloadData: false)
        let bytes     = expect File.readAllBytes(path)
        defer closeBytes(extension)

        // The last packet of a codec with blocks of varying size says how much its loss costs.
        let lost = sound.lost ? sound.lost : (expect whole.packet(whole.packetCount() - 1)).sampleFrameCount
        let cut  = expect openBytes(bytes[until bytes.count - 1], extension)
        requirePrefix(ref cut, ref whole, whole.sampleFrameCount() - lost, sound.name)

        let start = whole.isPacketStream() ? (expect whole.packet(0)).sourceOffset : whole.dataOffset
        requireError(try openBytes(bytes.toSlice()[until start], extension), Errors.InvalidFormatError)
        requireError(try openBytes(bytes[until start + 1], extension), Errors.InvalidFormatError)
    }
}

// The padding that the information frame of an MP3 file declares belongs to the end that a cut file
// has lost, so its last frames are heard whole. The declared frame count shows the cut even when
// it falls between two frames.
#test
{
    let path  = audioGetTestFixturePath("mp3-mpeg25-gapless-11025.mp3")
    let whole = expect SoundFile.load(path)
    let bytes = expect File.readAllBytes(path)
    defer closeBytes("mp3")
    Swag.require(whole.trailingTrim != 0 and not whole.isIncomplete())

    let kept = whole.packetCount() - 2
    let cut  = expect openBytes(bytes[until (expect whole.packet(kept)).sourceOffset], "mp3")
    Swag.require(cut.trailingTrim == 0)
    requirePrefix(ref cut, ref whole, kept * 576 - whole.leadingTrim, "between frames")
}

// A page can end the last complete packet of a cut Ogg file and start one whose end is lost.
#test
{
    let wholePath = audioGetTestFixturePath("flac-stereo-44100.oga")
    let whole = expect SoundFile.load(wholePath)
    let bytes = expect File.readAllBytes(audioGetTestFixturePath("flac-stereo-44100.oga"))
    let first = expect whole.packet(0)
    let page  = expect Ogg.readPageHeader(bytes.toSlice(), first.sourceOffset)
    defer closeBytes("oga")

    // Keep two complete frames and one segment of the third one.
    var segments, bodyBytes, frames: u32
    while frames < 3
    {
        if page.lacing[segments] < 255 or frames == 2
        {
            frames += 1
        }

        bodyBytes += page.lacing[segments]
        segments  += 1
    }

    Swag.require(page.lacing[segments - 1] == 255)
    let body    = first.sourceOffset + page.headerBytes
    let samples = expect packetFrameCount(.Flac, bytes[body until body + 16])

    var cutPage: Array!{u8}
    cutPage.add(bytes[first.sourceOffset until first.sourceOffset + Ogg.PageHeaderSize + segments])
    cutPage.add(bytes[body until body + bodyBytes])
    cutPage[5]  = 0
    cutPage[26] = cast(u8, segments)
    var writer = ByteStream.openWrite(ref cutPage)
    writer.setPosition(6)
    writer.writeLittleEndian(cast(u64, 2 * samples))
    oggRefreshTestChecksum(ref cutPage)

    var file: Array!{u8}
    file.add(bytes[until first.sourceOffset])
    file.add(cutPage.toSlice())
    let between = expect openBytes(file.toSlice(), "oga")
    requirePrefix(ref between, ref whole, 2 * samples, "cut between pages")

    // The next page states no granule position, as no packet ends on it, and the file ends inside
    // the page after it.
    cutPage[5]  = Ogg.ContinuedPacket
    cutPage[18] += 1
    for index in 8
    {
        cutPage[6 + index] = 0xFF
    }

    cutPage.resize(Ogg.PageHeaderSize)
    cutPage[26] = 1
    cutPage.add(255)
    cutPage.add(bytes[body until body + 255])
    oggRefreshTestChecksum(ref cutPage)
    file.add(cutPage.toSlice())
    file.add(cutPage[until 30])
    let inside = expect openBytes(file.toSlice(), "oga")
    requirePrefix(ref inside, ref whole, 2 * samples, "cut inside a page")
}

// A damaged FLAC frame is not the end of the stream when others follow it.
#test
{
    let path  = audioGetTestFixturePath("flac-stereo-44100.flac")
    let sound = expect SoundFile.load(path)
    var bytes = expect File.readAllBytes(path)
    defer closeBytes("flac")

    let packet = expect sound.packet(1)
    bytes[packet.sourceOffset + packet.byteSize / 2] ^= 0x55
    requireError(try openBytes(bytes.toSlice(), "flac"), Errors.InvalidFormatError)
}

// ID3 tags before, between and after ADTS frames are not sound, and a file can start inside a frame.
#test
{
    const Tag: [14] u8 = ['I', 'D', '3', 4, 0, 0, 0, 0, 0, 4, 0xFF, 0xF1, 0x50, 0x80]

    let path   = audioGetTestFixturePath("aac-lc-stereo-44100.aac")
    let whole  = expect SoundFile.load(path)
    let bytes  = expect File.readAllBytes(path)
    let second = (expect whole.packet(1)).sourceOffset - 7
    let third  = (expect whole.packet(2)).sourceOffset - 7
    defer closeBytes("aac")

    var trailer: [128] u8
    trailer[0] = 'T'
    trailer[1] = 'A'
    trailer[2] = 'G'

    var tagged: Array!{u8}
    tagged.add(Tag)
    tagged.add(Tag)
    tagged.add(bytes[until third])
    tagged.add(Tag)
    tagged.add(bytes[third until])
    tagged.add(trailer)
    Swag.require(SoundFile.tryDetectFormat(tagged.toSlice()))
    let sound = expect openBytes(tagged.toSlice(), "aac")
    Swag.require(sound.packetCount() == whole.packetCount() and not sound.isIncomplete())
    let pcm      = expect audioDecodeSoundPcm16(ref sound)
    let expected = expect audioDecodeSoundPcm16(ref whole)
    Swag.require(Slice.equals(pcm.toSlice(), expected.toSlice()))

    let joined = expect openBytes(bytes[second + 5 until], "aac")
    Swag.require(joined.packetCount() == whole.packetCount() - 2)
    Swag.require((expect joined.packet(0)).sourceOffset == third + 7 - (second + 5))
}

// PCM playback needs neither the byte rate nor a RIFF size that covers every chunk.
#test
{
    let wholePath = audioGetTestFixturePath("pcm16-stereo.wav")
    let whole = expect SoundFile.load(wholePath)
    let bytes = expect File.readAllBytes(audioGetTestFixturePath("pcm16-stereo.wav"))
    defer closeBytes("wav")

    // RIFF size short of the data, average byte rate, and a size no writer went back to fill.
    let fields: [..] const struct {at: u64, value: u32} = [{at: 4, value: 32}, {at: 28, value: 1}, {at: 40, value: Swag.U32.Max}]
    for field in fields
    {
        var changed = bytes
        var writer  = ByteStream.openWrite(ref changed)
        writer.setPosition(field.at)
        writer.writeLittleEndian(field.value)
        let sound = expect openBytes(changed.toSlice(), "wav")
        Swag.require(not sound.isIncomplete() and sound.sampleFrameCount() == whole.sampleFrameCount())
        let pcm      = expect audioDecodeSoundPcm16(ref sound)
        let expected = expect audioDecodeSoundPcm16(ref whole)
        Swag.require(Slice.equals(pcm.toSlice(), expected.toSlice()))
    }
}
