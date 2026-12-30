#global private

using Core, Core.Errors, Audio

// Long enough for the reader to open the beginning alone.
const LongFileBytes = 36 * 1024 * 1024_u64

struct LongFile
{
    path:   String
    copies: u64
}

impl LongFile
{
    mtd opDrop() { discard catch File.delete(.path) }
}

// Repeats a fixture until the reader calls it long, then adds `tail`.
func repeatFixture(name: string, tail: [..] const u8 = [])->LongFile
{
    let piece = expect File.readAllBytes(videoFixturePath(name))
    var bytes:  Array!{u8}
    var result: #returntype
    bytes.reserve(LongFileBytes + piece.count + tail.count)
    while bytes.count < LongFileBytes
    {
        bytes.add(piece.toSlice())
        result.copies += 1
    }

    bytes.add(tail)
    let fileName = Format.toString("video-long-%{#0}%{#1}", Guid128.random(), Path.extension(name) orelse "")
    result.path = Path.combine(Env.getSpecialDirectory(.Temp), fileName)
    expect File.writeAllBytes(result.path, bytes.toSlice())
    return result
}

func requirePicture(reader: *Reader, hashes: *const Array!{u8}, index: u64)
{
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, index)
    var hash: Hash.Sha256
    hash.reset()
    hash.update(picture.luma.toSlice())
    hash.update(picture.chromaB.toSlice())
    hash.update(picture.chromaR.toSlice())
    let at = index * 32 % hashes.count
    for word, part in hash.finalize()
    {
        let offset = at + part * 4
        Swag.require(word == Math.make32(hashes[offset], hashes[offset + 1], hashes[offset + 2], hashes[offset + 3]))
    }
}

// Pictures keep their rank and their time from the first index of a long file to the complete one.
#test
{
    let file   = repeatFixture("ffmpeg-ts-avc-open-gop-wrap.ts")
    let total  = file.copies * 40
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-ts-avc-open-gop-wrap.sha256"))
    var reader = expect Reader.open(file.path)
    Swag.require(reader.width() == 128 and reader.frameRate().framesPerSecond() > 24)
    Swag.require(reader.audioTrackCount() == 1)

    // Repeated clocks say nothing of the length: it follows from the size.
    let expected = cast(f64, total) / 25
    Swag.require(Math.abs(reader.durationInSeconds() - expected) < expected / 20)
    for index in 45_u64
    {
        requirePicture(ref reader, ref hashes, index)
    }

    // The last picture of the file is not known before all of it is read.
    requirePicture(ref reader, ref hashes, total - 1)

    // The picture can be there a moment before the index says that it is whole.
    reader.waitForIndex()
    Swag.require(reader.frameCount() == total)
    Swag.require((unwrap reader.audioTrack(0)).durationInSeconds() > expected * 0.9)
    for index in [17_u64, total / 2 + 13, 9]
    {
        requirePicture(ref reader, ref hashes, index)
    }

    var rejected: Swag.Error
    var picture:  PlanarFrame
    discard catch reader.decodeFramePlanesInto(ref picture, total) into rejected
    Swag.require(rejected.value() is BadParameterError)
}

// The first index covers a part of the file and agrees with the complete one.
#test
{
    let file   = repeatFixture("ffmpeg-ts-avc-open-gop-wrap.ts")
    var source = expect ByteSource.openFile(file.path)
    var index: ProgressiveIndex!{MpegTs.StreamIndex}
    expect index.open(ref source, {})
    let first = unwrap index.windows[0]
    let known = first.info.frameCount
    Swag.require(first.isPrefix and known > 40 and known < file.copies * 40 / 2)
    index.waitForIndex()
    Swag.require(index.frameCount() != 0)

    let whole = index.latest()
    Swag.require(whole != first and not whole.isPrefix)
    for rank in known
    {
        Swag.require(first.frameTimestamp(rank) == whole.frameTimestamp(rank))
        Swag.require(first.syncRankAt(rank) == Math.min(whole.syncRankAt(rank), known))
    }

    // Pictures the first index has still come from it.
    Swag.require((expect index.select(known - 1)) == first)
    Swag.require((expect index.select(known)) == whole)
    Swag.require((expect index.select(0)) == whole)
}

// Program streams and bare video streams open the same way.
#test
{
    for name in ["ffmpeg-mpeg2-ac3.vob", "generated-mpeg2-frames.m2v"]
    {
        let isProgram = Path.hasExtension(name, ".vob")
        let single    = expect Reader.open(videoFixturePath(name))
        let file      = repeatFixture(name)
        let total     = file.copies * single.frameCount()
        var reader    = expect Reader.open(file.path)
        var picture: PlanarFrame
        expect reader.decodeFramePlanesInto(ref picture, 0)
        Swag.require(reader.audioTrackCount() == cast(u32, isProgram))
        reader.waitForIndex()
        Swag.require(reader.frameCount() == total)
        expect reader.decodeFramePlanesInto(ref picture, total - 1)
    }
}

// Whether `sound` holds the tone of `expected` hertz around `seconds`.
func hasToneAt(sound: *const SoundFile, seconds, expected: f64)->bool
{
    const Frames = 2400_u64
    let channels = cast(u64, sound.numChannels())
    var samples: Array!{s16}
    samples.resize(Frames * channels)
    expect sound.decodePcm16(cast(u64, seconds * cast(f64, sound.sampleRateHz())), samples.toSlice())
    var crossings = 0_u32
    for frame in 1_u64 until Frames where samples[(frame - 1) * channels] < 0 and samples[frame * channels] >= 0
    {
        crossings += 1
    }

    return Math.abs(cast(f64, crossings) - expected * cast(f64, Frames) / cast(f64, sound.sampleRateHz())) <= 1
}

// Opens the long sound `path`, which lasts `duration` seconds, and requires that its beginning plays first.
func requireLongSound(path: string, duration: f64, tolerance = 0.05)
{
    // Held, the index of the whole file cannot arrive before the one of the beginning is looked at.
    Atomic.exchange(ref g_HoldIndexing, 1)
    defer Atomic.exchange(ref g_HoldIndexing, 0)
    var reader = expect Reader.open(path)
    Swag.require(reader.width() == 0 and reader.frameCount() == 0 and reader.audioTrackCount() == 1)

    // The index of the beginning stays with the reader.
    let first = unwrap reader.audioTrack(0)
    Swag.require(Math.abs(reader.durationInSeconds() - duration) < duration / 100)
    Swag.require(hasToneAt(first, 1, 440))
    Swag.require(reader.isIndexing())
    Atomic.exchange(ref g_HoldIndexing, 0)
    reader.waitForIndex()
    Swag.require(not reader.isIndexing())

    let whole = unwrap reader.audioTrack(0)
    Swag.require(first != whole and first.sampleFrameCount() < whole.sampleFrameCount() / 2)
    Swag.require(Math.abs(cast(f64, whole.durationInSeconds()) - duration) < tolerance)
    Swag.require(Math.abs(reader.durationInSeconds() - duration) < tolerance)

    // A copied piece can hold a silent start, which this place misses.
    Swag.require(hasToneAt(first, 1, 440) and hasToneAt(whole, duration - 0.5, 440))
}

// Returns one second of a tone of 440 hertz in stereo at 44100 hertz.
func secondOfTone()->Array!{u8}
{
    const SampleRate = 44_100_u64
    var result: #returntype
    for frame in SampleRate
    {
        let level = cast(s16, Math.round(9000 * Math.sin(440 * Math.ConstF64.TwoPi * cast(f64, frame) / SampleRate)))
        for _ in 2
        {
            result.addLittleEndian(level)
        }
    }

    return result
}

// Writes `bytes` where a test finds a long file.
func writeLongFile(bytes: [..] const u8, extension: string)->LongFile
{
    let fileName = Format.toString("video-long-%{#0}%{#1}", Guid128.random(), extension)
    let path     = Path.combine(Env.getSpecialDirectory(.Temp), fileName)
    expect File.writeAllBytes(path, bytes)
    return {path, 1}
}

// A long file of sound alone opens on its beginning too.
#test
{
    const Seconds  = 200_u64
    const Parts    = 25_u64
    const PartSize = 44_100 * 4 / Parts
    let tone = secondOfTone()

    // Tags of 40 milliseconds. The header declares no picture.
    var flash: Array!{u8}
    flash.add(cast([..] const u8, "FLV"))
    flash.add([1_u8, 4, 0, 0, 0, 9, 0, 0, 0, 0])
    for part in Seconds * Parts
    {
        const PlainPcm = 0x3F_u8
        let time = part * 1000 / Parts
        let size = PartSize + 1
        let at   = part % Parts * PartSize
        flash.add([8_u8, 0, cast(u8, size >> 8), cast(u8, size & 255)])
        flash.add([cast(u8, time >> 16), cast(u8, (time >> 8) & 255), cast(u8, time & 255), 0, 0, 0, 0, PlainPcm])
        flash.add(tone.toSlice()[at until at + PartSize])
        flash.addBigEndian(cast(u32, size + 11))
    }

    let file = writeLongFile(flash.toSlice(), ".flv")
    requireLongSound(file.path, cast(f64, Seconds))
}

// The metadata of this file describes sound alone, and states the length of one of the pieces.
#test
{
    const ContentStart = 6656_u64
    const FooterSize   = 140_u64
    const PieceSeconds = 0.4_f64
    let piece   = expect File.readAllBytes(videoFixturePath("generated-mxf-sound.mxf"))
    let content = piece.toSlice()[ContentStart until piece.count - FooterSize]
    var bytes: Array!{u8}
    var count: u64
    bytes.add(piece.toSlice()[until ContentStart])
    while bytes.count < LongFileBytes
    {
        bytes.add(content)
        count += 1
    }

    let file = writeLongFile(bytes.toSlice(), ".mxf")
    requireLongSound(file.path, cast(f64, count) * PieceSeconds)
}

// The tables of a transport stream, and the first megabytes of a program stream, tell that no picture comes. The clock
// breaks at the start of every copy: a program stream does not say to the sample where the one before it ends.
#test
{
    const PieceSeconds = 0.96_f64
    for entry in [{name: "ffmpeg-sine-mp2.ts", drift: 0.0}, {name: "ffmpeg-sine-mp2.mpg", drift: 0.01}]
    {
        let file   = repeatFixture(entry.name)
        let copies = cast(f64, file.copies)
        requireLongSound(file.path, copies * PieceSeconds, 0.05 + copies * entry.drift)
    }
}

// What the reader cannot index past the beginning stops playback there, with the reason.
#test
{
    // The pictures go on in a codec without a decoder.
    var other = expect File.readAllBytes(videoFixturePath("ffmpeg-ts-mpeg2-ac3.ts"))
    videoRetypeTrack(ref other, 0x100, 0x33)
    let file   = repeatFixture("ffmpeg-ts-avc-open-gop-wrap.ts", other.toSlice())
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-ts-avc-open-gop-wrap.sha256"))
    var reader = expect Reader.open(file.path)
    requirePicture(ref reader, ref hashes, 3)

    var rejected: Swag.Error
    var picture:  PlanarFrame
    discard catch reader.decodeFramePlanesInto(ref picture, file.copies * 40 - 1) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    Swag.require(reader.frameCount() == 0)
    requirePicture(ref reader, ref hashes, 4)
}

// A cancelled reader stops waiting, and closes without finishing its index.
#test
{
    let file = repeatFixture("ffmpeg-ts-avc-open-gop-wrap.ts")

    // Held, the background pass cannot complete before the cancellation.
    Atomic.exchange(ref g_HoldIndexing, 1)
    defer Atomic.exchange(ref g_HoldIndexing, 0)
    var reader = expect Reader.open(file.path)
    Swag.require(reader.frameCount() == 0)
    reader.requestCancel()

    var rejected: Swag.Error
    var picture:  PlanarFrame
    discard catch reader.decodeFramePlanesInto(ref picture, file.copies * 40 - 1) into rejected
    Swag.require(rejected.value() != null)
    reader.close()
}
