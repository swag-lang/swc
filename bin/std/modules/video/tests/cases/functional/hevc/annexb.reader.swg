#global private

using Core, Core.Errors

const Width        = 96
const Height       = 64
const Luma         = Width * Height
const Chroma       = Luma / 4
const PictureBytes = Luma + 2 * Chroma

func expectReferencePlane(actual: [..] const u8, reference: [*] const u8, bytesPerSample: u64)
{
    if bytesPerSample == 1
    {
        Swag.require(Memory.compare(actual.buffer, reference, actual.count) == 0)
        return
    }

    for index in actual.count
    {
        let offset = index * 2
        let value  = cast(u32, reference[offset]) | (cast(u32, reference[offset + 1]) << 8)
        let sample = cast(u8, Math.min((value + 2) >> 2, 255_u32))
        Swag.require(actual[index] == sample)
    }
}

func expectReferencePicture(reader: *Reader, picture: *PlanarFrame, bytes: [..] const u8, index: u64, bytesPerSample: u64)
{
    expect reader.decodeFramePlanesInto(picture, index)
    let offset = index * PictureBytes * bytesPerSample
    Swag.require(picture.width == Width and picture.height == Height)
    Swag.require(picture.luma.count == Luma and
                 picture.chromaB.count == Chroma and
                 picture.chromaR.count == Chroma)
    expectReferencePlane(picture.luma.toSlice(), bytes.buffer + offset, bytesPerSample)
    expectReferencePlane(picture.chromaB.toSlice(), bytes.buffer + offset + Luma * bytesPerSample, bytesPerSample)
    expectReferencePlane(picture.chromaR.toSlice(), bytes.buffer + offset + (Luma + Chroma) * bytesPerSample, bytesPerSample)
}

// Main 10 with B pictures, two IDR groups and no access unit delimiters.
#test
{
    Swag.require(Reader.canOpen("capture.HEVC") and Reader.canOpen("capture.h265"))
    var reader = expect Reader.open(videoFixturePath("ffmpeg-hevc-annexb-main10.hevc"))
    Swag.require(reader.hasPlanarFrames() and reader.frameCount() == 12)
    Swag.require(reader.frameRate() == expect FrameRate.create(30_000, 1001))
    Swag.require(reader.syncFrameAt(0) == 0 and reader.syncFrameAt(1) == 6 and reader.syncFrameAt(7) == 12)
    Swag.require(Math.abs(reader.frameTimestamp(11) - 11 * 1001.0 / 30_000) < 0.000_000_01)
    Swag.require(reader.frameAtTime(0.201) == 6)

    let expected = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-main10.yuv"))
    Swag.require(expected.count == reader.frameCount() * PictureBytes * 2)
    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        expectReferencePicture(ref reader, ref picture, expected.toSlice(), index, 2)
    }
}

#test
{
    let bytes    = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-main10.hevc"))
    let expected = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-main10.yuv"))
    var reader   = expect Reader.openMemory("capture.h265", bytes.toSlice())
    var picture: PlanarFrame
    for index in [8_u64, 0, 11, 6, 5, 1]
    {
        expectReferencePicture(ref reader, ref picture, expected.toSlice(), index, 2)
    }

    requireError(try reader.decodeFramePlanesInto(ref picture, 12), BadParameterError)
}

// Two independent slices per Main picture, with AUD and no VUI timing.
#test
{
    var reader   = expect Reader.open(videoFixturePath("ffmpeg-hevc-annexb-main.hevc"))
    let expected = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-main.yuv"))
    Swag.require(reader.frameCount() == 5 and reader.frameAtTime(0.121) == 3)
    Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))
    Swag.require(expected.count == reader.frameCount() * PictureBytes)

    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        expectReferencePicture(ref reader, ref picture, expected.toSlice(), index, 1)
    }
}

const DigestSize = 32_u64

func requireReferenceDigest(picture: *const PlanarFrame, digests: [..] const u8, index: u64)
{
    Swag.require(picture.width == Width and picture.height == Height)
    Swag.require(picture.luma.count == Luma and
                 picture.chromaB.count == Chroma and
                 picture.chromaR.count == Chroma)
    Swag.require(index < digests.count / DigestSize)

    var hash: Hash.Sha256
    hash.reset()
    hash.update(picture.luma.toSlice())
    hash.update(picture.chromaB.toSlice())
    hash.update(picture.chromaR.toSlice())
    let actual = hash.finalize()
    let offset = index * DigestSize
    for word in 8_u64
    {
        let at       = offset + word * 4
        let expected = (cast(u32, digests[at]) << 24) |
                       (cast(u32, digests[at + 1]) << 16) |
                       (cast(u32, digests[at + 2]) << 8) |
                       cast(u32, digests[at + 3])
        Swag.require(actual[word] == expected)
    }
}

// PPS ID zero changes before the second IDR and is inherited by the third IDR.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-hevc-annexb-renewed-pps.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-renewed-pps.sha256"))
    Swag.require(reader.frameCount() == 18 and reader.frameRate() == expect FrameRate.create(24, 1))
    Swag.require(reader.syncFrameAt(1) == 6 and reader.syncFrameAt(7) == 12)
    Swag.require(hashes.count == reader.frameCount() * DigestSize)

    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index)
    }

    for index in [16_u64, 1, 7, 0, 13, 5]
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index)
    }
}

// A fresh seek to a later IDR installs the effective PPS before any picture can run.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-renewed-pps.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-renewed-pps.sha256"))
    for start in [6_u64, 12]
    {
        var source = ByteSource.openMemory(bytes.toSlice())
        var reader:  Hevc.AnnexBReader
        let decoder: IDecoder       = ref reader
        let planar:  IPlanarDecoder = ref reader
        discard expect decoder.open(ref source)
        Swag.require(reader.stream.lanes.count == Math.clamp(Swag.workerCount(), 1_u32, 2_u32))
        expect decoder.seekFrame(ref source, start)
        Swag.require(reader.stream.nextDecode == reader.stream.sampleAtRank[start])

        var picture: PlanarFrame
        for index in start until start + 6
        {
            expect planar.decodeFramePlanes(ref source, ref picture)
            requireReferenceDigest(ref picture, hashes.toSlice(), index)
        }
    }
}

// A fourth IDR restores the first PPS. Replaying the first GOP supplies its original oracle.
#test
{
    var bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-renewed-pps.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-renewed-pps.sha256"))
    const FirstGopEnd = 7089_u64
    bytes.add(bytes.toSlice()[until FirstGopEnd])
    var reader = expect Reader.openMemory("restore-pps.hevc", bytes.toSlice())
    Swag.require(reader.frameCount() == 24)
    var picture: PlanarFrame
    for index in [18_u64, 22, 8, 1, 15, 23]
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index % 18)
    }
}

// A picture parameter set renewed before a B slice, with identical fields as far as that slice is
// concerned, leaves the pictures of the group unchanged.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-renewed-pps.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-renewed-pps.sha256"))
    const LastFirstGopSlice = 6226_u64
    const FirstGopEnd       = 7089_u64
    var midGop: Array!{u8}
    midGop.add(bytes.toSlice()[until LastFirstGopSlice])
    midGop.add(bytes.toSlice()[7168 until 7178])
    midGop.add(bytes.toSlice()[LastFirstGopSlice until FirstGopEnd])

    var reader = expect Reader.openMemory("mid-gop-pps.hevc", midGop.toSlice())
    Swag.require(reader.frameCount() == 6)
    var picture: PlanarFrame
    for index in [0_u64, 1, 2, 3, 4, 5, 2, 0]
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index)
    }
}

// The internal CRAs retain their RASLs, including the groups on both sides of the POC wrap.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.sha256"))
    Swag.require(reader.frameCount() == 72 and reader.frameRate() == expect FrameRate.create(24, 1))
    Swag.require(reader.syncFrameAt(1) == 6 and reader.syncFrameAt(63) == 66 and reader.syncFrameAt(70) == 72)
    Swag.require(hashes.count == reader.frameCount() * DigestSize)

    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index)
    }
}

// A CRA is its own seek anchor. An earlier-displayed RASL needs the preceding anchor.
#test
{
    let bytes                   = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    let hashes                  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.sha256"))
    var source                  = ByteSource.openMemory(bytes.toSlice())
    var reader:  Hevc.AnnexBReader
    let decoder: IDecoder       = ref reader
    let planar:  IPlanarDecoder = ref reader
    discard expect decoder.open(ref source)

    expect decoder.seekFrame(ref source, 66)
    Swag.require(reader.stream.nextDecode == reader.stream.sampleAtRank[66])

    var picture: PlanarFrame
    for index in [66_u64, 67, 69, 71, 65, 66, 67, 68, 64, 6, 4, 0]
    {
        expect decoder.seekFrame(ref source, index)
        if index == 65
        {
            Swag.require(reader.stream.nextDecode == reader.stream.sampleAtRank[60])
        }

        expect planar.decodeFramePlanes(ref source, ref picture)
        requireReferenceDigest(ref picture, hashes.toSlice(), index)
    }
}

// FFmpeg's standalone decode of each CRA cut equals the uninterrupted reference
// starting at that CRA's display rank. The two leading RASLs of the cut never get ranks.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.sha256"))
    for cut in [{offset: 1636_u64, rank: 6_u64},
                {offset: 15894_u64, rank: 42_u64},
                {offset: 25311_u64, rank: 66_u64}]
    {
        var reader = expect Reader.openMemory("cut.hevc", bytes.toSlice()[cut.offset to])
        Swag.require(reader.frameCount() == 72 - cut.rank and reader.syncFrameAt(0) == 0)
        var picture: PlanarFrame
        for index in reader.frameCount()
        {
            expect reader.decodeFramePlanesInto(ref picture, index)
            requireReferenceDigest(ref picture, hashes.toSlice(), cut.rank + index)
        }
    }
}

// Leading RADLs can be decoded from the IDR itself and therefore keep their places
// before it in display order, even when the stream opens at that IDR.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-radl.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-radl.sha256"))
    var full   = expect Reader.openMemory("radl.h265", bytes.toSlice())
    Swag.require(full.frameCount() == 14 and full.syncFrameAt(4) == 6)
    var picture: PlanarFrame
    for index in [0_u64, 4, 5, 6, 8, 12, 11, 10, 3]
    {
        expect full.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index)
    }

    var cut = expect Reader.openMemory("radl-cut.h265", bytes.toSlice()[1633 to])
    Swag.require(cut.frameCount() == 10 and cut.syncFrameAt(0) == 2)
    for index in cut.frameCount()
    {
        expect cut.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), 4 + index)
    }
}

// A BLA starts a fresh POC range even when its LSB goes back through the wrap.
#test
{
    var bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.sha256"))
    const Entry = 25311_u64
    const Nal   = 25398_u64
    Swag.require(bytes[Nal] == cast(u8, Hevc.NalCraNut * 2))
    bytes[Nal] = cast(u8, Hevc.NalBlaWLp * 2)
    scope
    {
        var reader = expect Reader.openMemory("bla-w-lp.hevc", bytes.toSlice())
        Swag.require(reader.frameCount() == 70 and reader.syncFrameAt(63) == 64)
        var picture: PlanarFrame
        for index in reader.frameCount()
        {
            expect reader.decodeFramePlanesInto(ref picture, index)
            requireReferenceDigest(ref picture, hashes.toSlice(), index < 64 ? index : index + 2)
        }

        for index in [64_u64, 69, 63, 64, 65, 66, 7, 0]
        {
            expect reader.decodeFramePlanesInto(ref picture, index)
            requireReferenceDigest(ref picture, hashes.toSlice(), index < 64 ? index : index + 2)
        }
    }

    scope
    {
        var cut = expect Reader.openMemory("bla-entry.hevc", bytes.toSlice()[Entry to])
        Swag.require(cut.frameCount() == 6 and cut.syncFrameAt(0) == 0)
        var picture: PlanarFrame
        for index in cut.frameCount()
        {
            expect cut.decodeFramePlanesInto(ref picture, index)
            requireReferenceDigest(ref picture, hashes.toSlice(), 66 + index)
        }
    }
}

// A BLA with RADLs keeps them at the start of its own coded video sequence.
#test
{
    var bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-bla-w-radl.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-radl.sha256"))
    scope
    {
        var reader = expect Reader.openMemory("bla-w-radl.hevc", bytes.toSlice())
        Swag.require(reader.frameCount() == 14 and reader.syncFrameAt(4) == 6)
        var picture: PlanarFrame
        for index in reader.frameCount()
        {
            expect reader.decodeFramePlanesInto(ref picture, index)
            requireReferenceDigest(ref picture, hashes.toSlice(), index)
        }

        for index in [6_u64, 5, 6, 9, 4, 3, 10, 9]
        {
            expect reader.decodeFramePlanesInto(ref picture, index)
            requireReferenceDigest(ref picture, hashes.toSlice(), index)
        }
    }

    scope
    {
        var cut = expect Reader.openMemory("bla-radl-entry.hevc", bytes.toSlice()[1633 to])
        Swag.require(cut.frameCount() == 10 and cut.syncFrameAt(0) == 2)
        var picture: PlanarFrame
        for index in cut.frameCount()
        {
            expect cut.decodeFramePlanesInto(ref picture, index)
            requireReferenceDigest(ref picture, hashes.toSlice(), 4 + index)
        }
    }
}

#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-bla-n-lp.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-radl.sha256"))
    var reader = expect Reader.openMemory("bla-n-lp.hevc", bytes.toSlice())
    Swag.require(reader.frameCount() == 12 and reader.syncFrameAt(4) == 4)
    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index < 4 ? index : index + 2)
    }

    var cut = expect Reader.openMemory("bla-no-leading-entry.hevc", bytes.toSlice()[1633 to])
    Swag.require(cut.frameCount() == 8 and cut.syncFrameAt(0) == 0)
    for index in [0_u64, 4, 7, 5, 1]
    {
        expect cut.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index + 6)
    }
}

#test
{
    let incomplete: [5] u8 = [0, 0, 1, 0x40, 1]
    let forbidden:  [6] u8 = [0, 0, 1, 0xC0, 1, 0x80]
    let temporal:   [6] u8 = [0, 0, 1, 0x40, 0, 0x80]
    for bytes in [incomplete[until incomplete.count], forbidden[until forbidden.count], temporal[until temporal.count]]
    {
        requireError(try Reader.openMemory("invalid.hevc", bytes), InvalidFormatError)
    }
}

// A trailing SPS with another depth and rate names no picture, so it changes none of them.
#test
{
    var bytes     = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-main10.hevc"))
    let alternate = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-main.hevc"))
    var source    = ByteSource.openMemory(alternate.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)
    var unit: AnnexBNal
    while expect scanner.next(ref source, ref unit)
    {
        if alternate[unit.payload] >> 1 == Hevc.NalSps
        {
            bytes.add(alternate.toSlice()[unit.start until unit.payload + unit.size])
            break
        }
    }

    let clean  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-main10.hevc"))
    var alone  = expect Reader.openMemory("clean.hevc", clean.toSlice())
    var reader = expect Reader.openMemory("trailing-sps.hevc", bytes.toSlice())
    Swag.require(reader.frameCount() == alone.frameCount() and reader.frameRate() == alone.frameRate())
    var actual, expected: PlanarFrame
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref actual, index)
        expect alone.decodeFramePlanesInto(ref expected, index)
        Swag.require(actual.luma.toSlice() == expected.luma.toSlice())
    }
}

func expectNativePicture(picture: *Hevc.Frame, reference: [..] const u8, rank: u64)
{
    Swag.require(picture.bitDepth == 10)
    var offset = rank * PictureBytes * 2
    for component in 3
    {
        let width  = component == 0 ? Width : Width / 2
        let height = component == 0 ? Height : Height / 2
        let stride = component == 0 ? picture.strideLuma : picture.strideChroma
        let plane  = component == 0 ? picture.luma.storage() : (component == 1 ? picture.chromaB.storage() : picture.chromaR.storage())
        let start  = cast(u64, Hevc.FramePadding) * (stride + 1)
        for y in height
        {
            let row = plane + start + cast(u64, y) * stride
            for x in width
            {
                let expected = cast(u16, reference[offset]) | (cast(u16, reference[offset + 1]) << 8)
                Swag.require(row[x] == expected)
                offset += 2
            }
        }
    }

    // This harness has consumed the picture. Only reference use can keep it alive.
    picture.outputNeeded = false
}

// Compare the unreduced samples as well as the public planar output above.
#test
{
    let bytes     = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-main10.hevc"))
    let reference = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-main10.yuv"))
    var source    = ByteSource.openMemory(bytes.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)

    var decoder: Hevc.Decoder
    var unit:    AnnexBNal
    var count = 0_u64
    var first = 0_u64
    while expect scanner.next(ref source, ref unit)
    {
        let started = expect decoder.readNalUnit(bytes.toSlice()[unit.payload until unit.payload + unit.size])
        if started and decoder.finishedFrame
        {
            let picture = decoder.finishedFrame
            if picture.isIrap
            {
                first = count
            }

            expectNativePicture(picture, reference.toSlice(), first + cast(u64, picture.poc))
            decoder.finishedFrame = null
            count += 1
        }
    }

    let last = unwrap expect decoder.finishPicture()
    expectNativePicture(last, reference.toSlice(), first + cast(u64, last.poc))
    Swag.require(count + 1 == 12)
}

// EOS before the CRA at control rank 42 drops two pending outputs and two leading RASLs.
const EosMarker: [6] u8 = [0, 0, 1, 0x48, 1, 0x80]
const FirstEosOffset    = 15_894_u64
const SecondEosOffset   = 25_311_u64

func withEosMarkers(bytes: [..] const u8, boundaries: [..] const u64)->Array!{u8}
{
    var result: Array!{u8}
    var begin = 0_u64
    for end in boundaries
    {
        result.add(bytes[begin until end])
        result.add(EosMarker)
        begin = end
    }

    result.add(bytes[begin to])
    return result
}

#test
{
    let input  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.sha256"))
    let bytes  = withEosMarkers(input.toSlice(), [FirstEosOffset])
    var reader = expect Reader.openMemory("eos-cra.hevc", bytes.toSlice())
    Swag.require(reader.frameCount() == 68 and reader.syncFrameAt(37) == 38)
    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index < 38 ? index : index + 4)
    }

    for index in [38_u64, 37, 38, 39, 67, 0]
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index < 38 ? index : index + 4)
    }

    var cut = expect Reader.openMemory("eos-entry.hevc", bytes.toSlice()[FirstEosOffset to])
    Swag.require(cut.frameCount() == 30 and cut.syncFrameAt(0) == 0)
    for index in cut.frameCount()
    {
        expect cut.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), 42 + index)
    }
}

// Only the sequence after EOS carries an explicit picture output flag. Replaying the
// preceding sequence must read its original PPS. The last CRA inherits the new PPS.
#test
{
    let input  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    let tail   = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-cra-pps-tail.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.sha256"))
    var bytes: Array!{u8}
    bytes.add(input.toSlice()[until FirstEosOffset])
    bytes.add(EosMarker)
    bytes.add(tail.toSlice())

    var reader = expect Reader.openMemory("eos-cra-pps.hevc", bytes.toSlice())
    Swag.require(reader.frameCount() == 68 and reader.syncFrameAt(37) == 38 and reader.syncFrameAt(61) == 62)
    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index < 38 ? index : index + 4)
    }

    for index in [38_u64, 37, 39, 61, 62, 67, 0]
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index < 38 ? index : index + 4)
    }

    var cut = expect Reader.openMemory("eos-cra-pps-entry.hevc", tail.toSlice())
    Swag.require(cut.frameCount() == 30 and cut.syncFrameAt(0) == 0)
    for index in cut.frameCount()
    {
        expect cut.decodeFramePlanesInto(ref picture, index)
        requireReferenceDigest(ref picture, hashes.toSlice(), index + 42)
    }
}

#test
{
    let input  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    let tail   = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-cra-pps-tail.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.sha256"))
    var bytes: Array!{u8}
    bytes.add(input.toSlice()[until FirstEosOffset])
    bytes.add(EosMarker)
    bytes.add(tail.toSlice())
    for entry in [38_u64, 62]
    {
        var source = ByteSource.openMemory(bytes.toSlice())
        var reader:  Hevc.AnnexBReader
        let decoder: IDecoder       = ref reader
        let planar:  IPlanarDecoder = ref reader
        discard expect decoder.open(ref source)
        expect decoder.seekFrame(ref source, entry)
        Swag.require(reader.stream.nextDecode == reader.stream.sampleAtRank[entry])

        var picture: PlanarFrame
        for index in entry until entry + 6
        {
            expect planar.decodeFramePlanes(ref source, ref picture)
            requireReferenceDigest(ref picture, hashes.toSlice(), index + 4)
        }
    }
}

// A second EOS closes the new sequence. The CRA after the POC wrap starts a fresh range.
#test
{
    let input  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.sha256"))
    let bytes  = withEosMarkers(input.toSlice(), [FirstEosOffset, SecondEosOffset])
    var reader = expect Reader.openMemory("eos-cra-twice.hevc", bytes.toSlice())
    Swag.require(reader.frameCount() == 64 and reader.syncFrameAt(37) == 38 and reader.syncFrameAt(57) == 58)
    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        let original = index + (index >= 38 ? 4 : 0) + (index >= 58 ? 4 : 0)
        requireReferenceDigest(ref picture, hashes.toSlice(), original)
    }

    for index in [58_u64, 57, 58, 38, 37, 38, 63, 0]
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        let original = index + (index >= 38 ? 4 : 0) + (index >= 58 ? 4 : 0)
        requireReferenceDigest(ref picture, hashes.toSlice(), original)
    }
}

// A hidden P picture remains available for motion compensation after a seek.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-hevc-annexb-hidden-reference.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-hidden-reference.sha256"))
    Swag.require(reader.frameCount() == 8 and reader.syncFrameAt(0) == 0)
    Swag.require(reader.syncFrameAt(1) == 5 and reader.syncFrameAt(5) == 5)
    Swag.require(reader.hasPlanarFrames() and hashes.count == 8 * DigestSize)

    var picture: PlanarFrame
    for rank in [4_u64, 0, 1, 2, 3, 4, 5, 6, 7, 3, 1, 5, 0, 4, 6]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(picture.width == 96 and picture.height == 64 and picture.isValid())
        Swag.require(picture.chromaShift == 1 and not picture.fullHeightChroma)
        requireReferenceDigest(ref picture, hashes.toSlice(), rank)
    }
}

// EOS followed by BLA honors no_output_of_prior_pics_flag. The fixtures have
// two preceding pictures still pending when the BLA resets the picture order.
func checkBlaAfterEos(input, hashes: [..] const u8, boundary, nal, preceding, referenceStart, leading: u64)
{
    let following = hashes.count / DigestSize - referenceStart
    for suppress in [false, true]
    {
        var bytes = withEosMarkers(input, [boundary])
        let flag  = nal + 2 + EosMarker.count
        Swag.require((bytes[flag] & 0xC0) == 0x80)
        if suppress
        {
            bytes[flag] |= 0x40
        }

        let prefix = preceding - (suppress ? 2_u64 : 0_u64)
        var reader = expect Reader.openMemory("eos-bla.hevc", bytes.toSlice())
        var picture: PlanarFrame
        Swag.require(reader.frameCount() == prefix + following and reader.syncFrameAt(prefix) == prefix + leading)
        for rank in reader.frameCount()
        {
            expect reader.decodeFramePlanesInto(ref picture, rank)
            requireReferenceDigest(ref picture, hashes, rank < prefix ? rank : referenceStart + rank - prefix)
        }

        for rank in [prefix + leading, prefix - 1, prefix, reader.frameCount() - 1, 0_u64]
        {
            expect reader.decodeFramePlanesInto(ref picture, rank)
            requireReferenceDigest(ref picture, hashes, rank < prefix ? rank : referenceStart + rank - prefix)
        }

        var cut = expect Reader.openMemory("eos-bla-entry.hevc", bytes.toSlice()[boundary to])
        Swag.require(cut.frameCount() == following and cut.syncFrameAt(0) == leading)
        for rank in cut.frameCount()
        {
            expect cut.decodeFramePlanesInto(ref picture, rank)
            requireReferenceDigest(ref picture, hashes, referenceStart + rank)
        }
    }
}

#test
{
    var input  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.sha256"))
    const Nal = 15981_u64
    Swag.require(input[Nal] == cast(u8, Hevc.NalCraNut * 2))
    input[Nal] = cast(u8, Hevc.NalBlaWLp * 2)
    checkBlaAfterEos(input.toSlice(), hashes.toSlice(), FirstEosOffset, Nal, 40, 42, 0)
}

// Only the BLA sequence uses the renewed PPS's explicit picture output flag. With
// no_output_of_prior_pics_flag set, the preceding sequence needs its original syntax.
#test
{
    let input  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.sha256"))
    var tail   = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-cra-pps-tail.hevc"))
    const Nal = 88_u64
    Swag.require(tail[Nal] == cast(u8, Hevc.NalCraNut * 2))
    tail[Nal] = cast(u8, Hevc.NalBlaWLp * 2)

    var bytes: Array!{u8}
    bytes.add(input.toSlice()[until FirstEosOffset])
    bytes.add(tail.toSlice())
    checkBlaAfterEos(bytes.toSlice(), hashes.toSlice(), FirstEosOffset, FirstEosOffset + Nal, 40, 42, 0)
}

#test
{
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-radl.sha256"))
    let radl   = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-bla-w-radl.hevc"))
    let noLead = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-bla-n-lp.hevc"))
    checkBlaAfterEos(radl.toSlice(), hashes.toSlice(), 1633, 1719, 4, 4, 2)
    checkBlaAfterEos(noLead.toSlice(), hashes.toSlice(), 1633, 1719, 4, 6, 0)
}

// The two fields of a frame are shown together, whichever comes first. A field that lost the other one
// fills the frame alone.
#test
{
    for name in ["ffmpeg-hevc-fields", "generated-hevc-fields-bottom"]
    {
        let path   = videoFixturePath(Format.toString("%.hevc", name).toString())
        var reader = expect Reader.open(path)
        Swag.require(reader.width() == 64 and reader.height() == 96)
        Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))
        videoRequirePictures(ref reader, name)

        // A first seek decodes what the frame needs and nothing before it.
        for index in reader.frameCount()
        {
            var fresh = expect Reader.open(path)
            var first, second: PlanarFrame
            expect fresh.decodeFramePlanesInto(ref first, index)
            expect reader.decodeFramePlanesInto(ref second, index)
            Swag.require(first.luma.toSlice() == second.luma.toSlice() and first.chromaB.toSlice() == second.chromaB.toSlice())
        }
    }
}
