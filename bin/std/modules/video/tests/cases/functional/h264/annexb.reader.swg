#global private

using Core, Core.Errors

const Width        = 80
const Height       = 50
const Luma         = Width * Height
const Chroma       = Luma / 4
const PictureBytes = Luma + 2 * Chroma

func requireReferencePicture(reader: *Reader, picture: *PlanarFrame, bytes: [..] const u8, index: u64)
{
    expect reader.decodeFramePlanesInto(picture, index)
    let offset = index * PictureBytes
    Swag.require(picture.width == Width and picture.height == Height)
    Swag.require(picture.luma.count == Luma and
                 picture.chromaB.count == Chroma and
                 picture.chromaR.count == Chroma)
    Swag.require(Memory.compare(picture.luma.storage(), bytes.buffer + offset, Luma) == 0)
    Swag.require(Memory.compare(picture.chromaB.storage(), bytes.buffer + offset + Luma, Chroma) == 0)
    Swag.require(Memory.compare(picture.chromaR.storage(), bytes.buffer + offset + Luma + Chroma, Chroma) == 0)
}

// Twelve pictures with three slices each, two IDR groups, and no access unit delimiters.
// The fixture's B pictures are out of decode order.
#test
{
    Swag.require(Reader.canOpen("capture.H264") and Reader.canOpen("capture.264"))
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-annexb.h264"))
    let rate   = reader.frameRate()
    Swag.require(reader.hasPlanarFrames() and reader.frameCount() == 12)
    Swag.require(rate.numerator() == 30_000 and rate.denominator() == 1001)
    Swag.require(reader.syncFrameAt(0) == 0 and reader.syncFrameAt(1) == 6 and reader.syncFrameAt(7) == 12)
    Swag.require(Math.abs(reader.frameTimestamp(11) - 11 * 1001.0 / 30_000) < 0.000_000_01)
    Swag.require(reader.frameAtTime(0.201) == 6)

    let expected = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb.yuv"))
    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        requireReferencePicture(ref reader, ref picture, expected.toSlice(), index)
    }
}

#test
{
    let source   = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb.h264"))
    let expected = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb.yuv"))
    var reader   = expect Reader.openMemory("capture.264", source.toSlice())
    var picture: PlanarFrame
    for index in [8_u64, 0, 11, 6, 5, 1]
    {
        requireReferencePicture(ref reader, ref picture, expected.toSlice(), index)
    }

    var rejected: Swag.Error
    discard catch reader.decodeFramePlanesInto(ref picture, 12) into rejected
    Swag.require(rejected.value() is BadParameterError)
}

func requireAvcAnnexDigest(picture: *const PlanarFrame, hashes: [..] const u8, rank: u64)
{
    Swag.require(picture.width == Width and picture.height == Height)
    Swag.require(picture.luma.count == Luma and
                 picture.chromaB.count == Chroma and
                 picture.chromaR.count == Chroma)
    Swag.require(rank < hashes.count / 32)
    var hash: Hash.Sha256
    hash.reset()
    hash.update(picture.luma.toSlice())
    hash.update(picture.chromaB.toSlice())
    hash.update(picture.chromaR.toSlice())
    let actual = hash.finalize()
    for word in 8_u64
    {
        let at       = rank * 32 + word * 4
        let expected = (cast(u32, hashes[at]) << 24) | (cast(u32, hashes[at + 1]) << 16) |
                       (cast(u32, hashes[at + 2]) << 8) | cast(u32, hashes[at + 3])
        Swag.require(actual[word] == expected)
    }
}

// Two slices per picture. The second IDR replaces PPS ID zero, and the third IDR inherits it.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-annexb-renewed-pps.h264"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-renewed-pps.sha256"))
    Swag.require(reader.frameCount() == 18 and reader.frameRate() == expect FrameRate.create(24, 1))
    Swag.require(reader.syncFrameAt(1) == 6 and reader.syncFrameAt(7) == 12)
    Swag.require(hashes.count == 18 * 32)
    var picture: PlanarFrame
    for rank in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
    }

    for rank in [16_u64, 1, 7, 0, 13, 5]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
    }
}

// A fresh seek starts at its requested IDR before any pictures decode.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-renewed-pps.h264"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-renewed-pps.sha256"))
    for start in [6_u64, 12]
    {
        var source = ByteSource.openMemory(bytes.toSlice())
        var reader:  H264.AnnexBReader
        let decoder: IDecoder       = ref reader
        let planar:  IPlanarDecoder = ref reader
        discard expect decoder.open(ref source)
        expect decoder.seekFrame(ref source, start)
        Swag.require(reader.stream.nextDecode == reader.stream.sampleAtRank[start])

        var picture: PlanarFrame
        for rank in start until start + 6
        {
            expect planar.decodeFramePlanes(ref source, ref picture)
            requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
        }
    }
}

// A later IDR can restore the first PPS. Replaying the first GOP supplies its original oracle.
#test
{
    var bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-renewed-pps.h264"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-renewed-pps.sha256"))
    const FirstGopEnd = 6164_u64
    bytes.add(bytes.toSlice()[until FirstGopEnd])
    var reader = expect Reader.openMemory("restore-pps.h264", bytes.toSlice())
    Swag.require(reader.frameCount() == 24)
    var picture: PlanarFrame
    for rank in [18_u64, 22, 8, 1, 15, 23]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank % 18)
    }
}

// The second IDR selects PPS 2. A fresh seek to the third IDR inherits it from the second GOP.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-pps-ids.h264"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-pps-ids.sha256"))
    for start in [6_u64, 12]
    {
        var source                  = ByteSource.openMemory(bytes.toSlice())
        var reader:  H264.AnnexBReader
        let decoder: IDecoder       = ref reader
        let planar:  IPlanarDecoder = ref reader
        let info                    = expect decoder.open(ref source)
        Swag.require(info.frameCount == 18)
        expect decoder.seekFrame(ref source, start)
        Swag.require(reader.stream.nextDecode == reader.stream.sampleAtRank[start])

        var picture: PlanarFrame
        for rank in start until start + 6
        {
            expect planar.decodeFramePlanes(ref source, ref picture)
            requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
        }
    }
}

// A fourth IDR returns to PPS 1 with or without sending another copy of that PPS.
#test
{
    let input  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-pps-ids.h264"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-pps-ids.sha256"))
    const FirstPpsStart = 35_u64
    const FirstPpsEnd   = 45_u64
    const FirstGopEnd   = 6168_u64
    for repeatPps in [true, false]
    {
        var bytes: Array!{u8}
        bytes.add(input.toSlice())
        let prefixEnd = repeatPps ? FirstPpsEnd : FirstPpsStart
        bytes.add(input.toSlice()[until prefixEnd])
        bytes.add(input.toSlice()[FirstPpsEnd until FirstGopEnd])
        var reader = expect Reader.openMemory("restore-pps-id.h264", bytes.toSlice())
        Swag.require(reader.frameCount() == 24)
        Swag.require(reader.syncFrameAt(1) == 6 and reader.syncFrameAt(7) == 12 and reader.syncFrameAt(13) == 18)
        Swag.require(reader.frameRate() == expect FrameRate.create(24, 1))

        var picture: PlanarFrame
        for rank in reader.frameCount()
        {
            expect reader.decodeFramePlanesInto(ref picture, rank)
            requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank % 18)
        }

        for rank in [18_u64, 23, 12, 4, 20, 6, 0]
        {
            expect reader.decodeFramePlanesInto(ref picture, rank)
            requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank % 18)
        }
    }
}

// Three P pictures reset POC type 2 at ranks 2, 4 and 9. The underlying IDRs are at 0 and 6.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-annexb-mmco5-poc2.h264"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-mmco5-poc2.sha256"))
    Swag.require(reader.frameCount() == 12 and reader.frameRate() == expect FrameRate.create(24, 1))
    Swag.require(reader.syncFrameAt(0) == 0 and
                 reader.syncFrameAt(2) == 6 and
                 reader.syncFrameAt(4) == 6 and
                 reader.syncFrameAt(9) == 12)
    Swag.require(hashes.count == 12 * 32)

    var picture: PlanarFrame
    for rank in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
    }

    for rank in [9_u64, 1, 3, 7, 5, 11, 2, 10, 0]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
    }
}

// A fresh seek replays the preceding IDR even when the target follows an MMCO 5 reset.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-mmco5-poc2.h264"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-mmco5-poc2.sha256"))
    var picture: PlanarFrame
    for start in [3_u64, 5, 9]
    {
        var source = ByteSource.openMemory(bytes.toSlice())
        var reader:  H264.AnnexBReader
        let decoder: IDecoder       = ref reader
        let planar:  IPlanarDecoder = ref reader
        discard expect decoder.open(ref source)
        expect decoder.seekFrame(ref source, start)
        let sync = start < 6 ? 0_u64 : 6_u64
        Swag.require(reader.stream.nextDecode == reader.stream.sampleAtRank[sync])
        for rank in start until start + 2
        {
            expect planar.decodeFramePlanes(ref source, ref picture)
            requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
        }
    }

    const SecondGopStart = 6811_u64
    var cut = expect Reader.openMemory("second-idr.h264", bytes.toSlice()[SecondGopStart until bytes.count])
    Swag.require(cut.frameCount() == 6)
    for rank in cut.frameCount()
    {
        expect cut.decodeFramePlanesInto(ref picture, rank)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank + 6)
    }
}

// All three POC types preserve the same display ranks and seek points through these resets.
func requireAvcAnnexResetSequence(fixture: string, secondGopStart: u64)
{
    let path   = videoFixturePath(fixture)
    var reader = expect Reader.open(path)
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-mmco5-poc2.sha256"))
    Swag.require(reader.frameCount() == 12 and reader.frameRate() == expect FrameRate.create(24, 1))
    Swag.require(reader.syncFrameAt(0) == 0 and
                 reader.syncFrameAt(2) == 6 and
                 reader.syncFrameAt(4) == 6 and
                 reader.syncFrameAt(9) == 12)

    var picture: PlanarFrame
    for rank in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
    }

    for rank in [9_u64, 2, 10, 4, 5, 11, 3, 0, 6]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
    }

    let bytes = expect File.readAllBytes(path)
    for start in [2_u64, 3, 4, 5, 9, 10]
    {
        var source = ByteSource.openMemory(bytes.toSlice())
        var seekReader: H264.AnnexBReader
        let decoder:    IDecoder       = ref seekReader
        let planar:     IPlanarDecoder = ref seekReader
        discard expect decoder.open(ref source)
        expect decoder.seekFrame(ref source, start)
        let sync = start < 6 ? 0_u64 : 6_u64
        Swag.require(seekReader.stream.nextDecode == seekReader.stream.sampleAtRank[sync])
        expect planar.decodeFramePlanes(ref source, ref picture)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), start)
    }

    var cut = expect Reader.openMemory("second-idr.h264", bytes.toSlice()[secondGopStart until bytes.count])
    Swag.require(cut.frameCount() == 6)
    for rank in cut.frameCount()
    {
        expect cut.decodeFramePlanesInto(ref picture, rank)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank + 6)
    }
}

#test
{
    requireAvcAnnexResetSequence("ffmpeg-h264-annexb-mmco5-poc1.h264", 6812)
}

#test
{
    requireAvcAnnexResetSequence("ffmpeg-h264-annexb-mmco5-poc0.h264", 6816)
}

// The B picture at rank 5 uses its POC before marking for temporal direct prediction.
#test
{
    let bytes                   = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-mmco5-temporal.h264"))
    let hashes                  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-mmco5-temporal.sha256"))
    var source                  = ByteSource.openMemory(bytes.toSlice())
    var reader:  H264.AnnexBReader
    let decoder: IDecoder       = ref reader
    let planar:  IPlanarDecoder = ref reader
    let info                    = expect decoder.open(ref source)
    Swag.require(info.frameCount == 12 and decoder.syncFrameAt(5) == 6)

    var picture: PlanarFrame
    for rank in info.frameCount
    {
        expect planar.decodeFramePlanes(ref source, ref picture)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
    }

    Swag.require(reader.stream.threadedHighWater == reader.stream.laneCount)
    for rank in [5_u64, 4, 8, 2, 5]
    {
        expect decoder.seekFrame(ref source, rank)
        expect planar.decodeFramePlanes(ref source, ref picture)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
    }
}

// A new weighted-P flag in the middle of a group leaves this B picture unchanged.
#test
{
    let bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-renewed-pps.h264"))
    const LastFirstGopPicture = 5486_u64
    const FirstGopEnd         = 6164_u64
    var midGop: Array!{u8}
    midGop.add(bytes.toSlice()[until LastFirstGopPicture])
    midGop.add(bytes.toSlice()[6199 until 6209])
    midGop.add(bytes.toSlice()[LastFirstGopPicture until FirstGopEnd])

    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-renewed-pps.sha256"))
    var reader = expect Reader.openMemory("mid-gop-pps.h264", midGop.toSlice())
    Swag.require(reader.frameCount() == 6)
    var picture: PlanarFrame
    for rank in [0_u64, 1, 2, 3, 4, 5, 2, 0]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        requireAvcAnnexDigest(ref picture, hashes.toSlice(), rank)
    }
}

#test
{
    let invalidPrefix: [5] u8 = [4, 0, 0, 1, 7]
    let emptyNal:      [6] u8 = [0, 0, 1, 0, 0, 1]
    let forbiddenBit:  [5] u8 = [0, 0, 1, 0x87, 0x80]
    var rejected:      Swag.Error
    for bytes in [invalidPrefix[until invalidPrefix.count], emptyNal[until emptyNal.count], forbiddenBit[until forbiddenBit.count]]
    {
        discard catch Reader.openMemory("invalid.h264", bytes) into rejected
        Swag.require(rejected.value() is InvalidFormatError)
    }

    var truncated = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb.h264"))
    truncated.add([0_u8, 0, 0, 1])
    discard catch Reader.openMemory("truncated.h264", truncated.toSlice()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// The index only reads slice headers. Decoding still requires every slice of the last picture.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb.h264"))
    var source = ByteSource.openMemory(bytes.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)

    var last: AnnexBNal
    while expect scanner.next(ref source, ref last) {}

    var reader = expect Reader.openMemory("partial-picture.h264", bytes.toSlice()[until last.start])
    Swag.require(reader.frameCount() == 12)
    var picture:  PlanarFrame
    var rejected: Swag.Error

    // The final coded access unit is a B picture displayed before the final P picture.
    discard catch reader.decodeFramePlanesInto(ref picture, 10) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// A sequence without VUI has the same decoded pictures on the fallback clock.
#test
{
    var reader   = expect Reader.open(videoFixturePath("ffmpeg-h264-annexb-no-vui.h264"))
    let expected = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb.yuv"))
    let rate     = reader.frameRate()
    Swag.require(rate.numerator() == 25 and rate.denominator() == 1)
    Swag.require(reader.frameCount() == 12 and reader.frameAtTime(0.241) == 6)

    var picture: PlanarFrame
    requireReferencePicture(ref reader, ref picture, expected.toSlice(), 6)
    requireReferencePicture(ref reader, ref picture, expected.toSlice(), 0)
}

// A different definition of the SPS after the last picture changes none.
#test
{
    var bytes     = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb.h264"))
    let alternate = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-no-vui.h264"))
    var source    = ByteSource.openMemory(alternate.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)

    var unit: AnnexBNal
    var found = false
    while expect scanner.next(ref source, ref unit)
    {
        if (alternate[unit.payload] & 31) == 7
        {
            bytes.add(alternate.toSlice()[unit.start until unit.payload + unit.size])
            found = true
            break
        }
    }

    Swag.require(found)
    let expected = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb.yuv"))
    var reader   = expect Reader.openMemory("changing.h264", bytes.toSlice())
    Swag.require(reader.frameCount() == 12)
    var picture: PlanarFrame
    for rank in [0_u64, 11, 5]
    {
        requireReferencePicture(ref reader, ref picture, expected.toSlice(), rank)
    }
}

// A start code's zero run and terminating one can lie in different file windows.
#test
{
    const Boundary = ByteSource.WindowSize
    var bytes: Array!{u8}
    bytes.resize(Boundary + 4)
    Memory.set(bytes.storage(), 0x55, bytes.count)
    bytes[0]            = 0
    bytes[1]            = 0
    bytes[2]            = 1
    bytes[Boundary - 2] = 0
    bytes[Boundary - 1] = 0
    bytes[Boundary]     = 1
    bytes[Boundary + 2] = 0
    bytes[Boundary + 3] = 0

    let path = videoTempPath("annexb-window", "h264")
    expect File.writeAllBytes(path, bytes.toSlice())
    defer catch File.delete(path)

    var source = expect ByteSource.openFile(path)
    var scanner: AnnexBScanner
    expect scanner.open(ref source)
    var unit: AnnexBNal
    Swag.require(expect scanner.next(ref source, ref unit))
    Swag.require(unit.start == 0 and unit.payload == 3 and unit.size == Boundary - 5)

    expect source.seek(2)
    Swag.require(expect scanner.next(ref source, ref unit))
    Swag.require(unit.start == Boundary - 2 and unit.payload == Boundary + 1 and unit.size == 1)
    Swag.require(not (expect scanner.next(ref source, ref unit)))
}
