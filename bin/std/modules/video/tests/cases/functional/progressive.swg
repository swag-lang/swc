#global private

using Core, Core.Errors

// Long enough for the reader to open the beginning alone.
const LongFileBytes = 36 * 1024 * 1024_u64

struct LongFile
{
    path:   String
    copies: u64
}

impl LongFile
{
    mtd opDrop() { discard catch File.delete(.path); }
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
    let fileName = Format.toString("video-long-%%", Guid128.random(), Path.extension(name) orelse "")
    result.path = Path.combine(Env.getSpecialDirectory(.Temp), fileName)
    expect File.writeAllBytes(result.path, bytes.toSlice())
    return result
}

func waitForIndex(reader: *Reader)
{
    while not reader.frameCount()
    {
        Threading.Thread.sleep(1_ms)
    }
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
    while not index.frameCount()
    {
        Threading.Thread.sleep(1_ms)
    }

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
        waitForIndex(ref reader)
        Swag.require(reader.frameCount() == total)
        expect reader.decodeFramePlanesInto(ref picture, total - 1)
    }
}

// What the reader cannot index past the beginning stops playback there, with the reason.
#test
{
    let other  = expect File.readAllBytes(videoFixturePath("ffmpeg-ts-mpeg2-ac3.ts"))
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
    let file   = repeatFixture("ffmpeg-ts-avc-open-gop-wrap.ts")
    var reader = expect Reader.open(file.path)
    reader.requestCancel()
    if not reader.frameCount()
    {
        var rejected: Swag.Error
        var picture:  PlanarFrame
        discard catch reader.decodeFramePlanesInto(ref picture, file.copies * 40 - 1) into rejected
        Swag.require(rejected.value() != null)
    }

    reader.close()
}
