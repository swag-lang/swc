#global private

using Core, Core.Errors

// Decodes a whole elementary stream and compares every sample of its pictures, in display order,
// with one digest of the planar output FFmpeg writes for the same stream.
func checkStreamDigest(name: string, pictures: u64, digest: string)
{
    var reader = expect Reader.open(videoFixturePath(name))
    Swag.require(reader.frameCount() == pictures)
    Swag.require(digestPictures(ref reader, pictures) == digest)
}

// Returns the SHA-256 digest of the first `pictures` pictures, in lowercase hexadecimal.
func digestPictures(reader: *Reader, pictures: u64)->String
{
    var hash: Hash.Sha256
    hash.reset()
    var picture: PlanarFrame
    for index in pictures
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        hash.update(picture.luma.toSlice())
        hash.update(picture.chromaB.toSlice())
        hash.update(picture.chromaR.toSlice())
    }

    const Digits = "0123456789abcdef"
    var text: String
    for word in hash.finalize()
    {
        for nibble in 8_u32
        {
            text.append(Digits[cast(u64, (word >> (28 - nibble * 4)) & 15)])
        }
    }

    return text
}

// Replaces the bottom field of a picture with a copy of the top one.
func doubleTopField(picture: *PlanarFrame)
{
    func doubleTopRows(plane: *Array!{u8}, stride: u64)
    {
        for pair in plane.count / (stride * 2)
        {
            let row = plane.storage() + pair * 2 * stride
            Memory.copy(row + stride, row, stride)
        }
    }

    doubleTopRows(ref picture.luma, cast(u64, picture.strideLuma))
    doubleTopRows(ref picture.chromaB, cast(u64, picture.strideChroma))
    doubleTopRows(ref picture.chromaR, cast(u64, picture.strideChroma))
}

func isSamePicture(a, b: PlanarFrame)->bool
{
    return Slice.equals(a.luma.toSlice(), b.luma.toSlice()) and
           Slice.equals(a.chromaB.toSlice(), b.chromaB.toSlice()) and
           Slice.equals(a.chromaR.toSlice(), b.chromaR.toSlice())
}

// B_8x8 macroblocks that mix direct quadrants with smaller partitions: a direct quadrant stays
// hidden from the partitions decoded before it.
#test
{
    checkStreamDigest("jvt-sl1-sva-b.h264", 33, "ba7d65df54789ae453eeb4e5f9d9e11b115220893394c62d65aea139604c796e")
}

// Scaling lists that fall back to the default matrices.
#test
{
    checkStreamDigest("jvt-hcafr1-hhi.h264", 10, "0df5e4159c0eb2cf35887bed1a360b07f5eac989ec55d2f39055a62f9f7ed853")
}

// A picture set whose absent lists fall back to the default matrices, as the sequence set has none.
#test
{
    checkStreamDigest("ffmpeg-h264-default-scaling.h264", 4, "c384d2acd016aff5761024def55b6484b350a2576a2f49693f5995ec64290640")
}

// Field pictures: pairs among whole frames with CABAC, then pairs alone with CAVLC.
#test
{
    checkStreamDigest("jvt-hcaff1-hhi.h264", 10, "42c3043b9c15d0241d6280cbcb6c88817b65929b7b0f219517b1ac13ff7ef65f")
    checkStreamDigest("jvt-hpcvfl-brcm-a-start.h264", 3, "425802f3fa64a09b4e316b5ab0d26bedb9dd035ed219b15493fd8aa82b673f9f")
}

// Frames that choose field or frame coding for each macroblock pair, alone and among field pairs.
#test
{
    checkStreamDigest("jvt-hcamff1-hhi.h264", 10, "9b7ccb3954946bd35be6a6be56e0eb724aac760039054248f13fa1a6748166ea")
    checkStreamDigest("jvt-capama3-sand-f-start.h264", 3, "09b336afdf68acc2b11ea0b602f3b1c3afc420a9bf6a5190897f14adbcc06fbc")
}

// Adaptive frames with several slices, temporal direct prediction, and a B pyramid in CAVLC.
#test
{
    checkStreamDigest("ffmpeg-h264-mbaff-cavlc.h264", 8, "5cb3222eb5ce81755013d15bbaa551fdf0a4d6a9d85442f78bca4629ad7e9ae3")
}

// Adaptive frames in the other chroma formats.
#test
{
    checkStreamDigest("ffmpeg-h264-mbaff-cabac-422.h264", 8, "807af2eb5059154ea0fcb36825c0e60ee95c16f2f18cd55a1bf99c3a4b44b2f4")
    checkStreamDigest("ffmpeg-h264-mbaff-cabac-444.h264", 6, "c912bc35dbd632a9b9df4e16feacde005134f9b242c5ce66e54267f890fb8ef9")
}

// Raw macroblocks between CABAC ones, which restart the arithmetic decoder.
#test
{
    checkStreamDigest("ffmpeg-h264-mbaff-cabac-pcm.h264", 3, "6a7ca8e38115a830260c5f385a4a8d3abc5d7d1a682ae5f0574bf64ab337bff8")
}

// A frame whose second field is missing shows the rows of the first one twice.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("jvt-hpcvfl-brcm-a-start.h264"))
    var source = ByteSource.openMemory(bytes.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)

    var last: AnnexBNal
    while expect scanner.next(ref source, ref last) {}

    var whole = expect Reader.openMemory("whole.h264", bytes.toSlice())
    var cut   = expect Reader.openMemory("lone-field.h264", bytes.toSlice()[until last.start])
    Swag.require(cut.frameCount() == 3)

    // The last frame in coding order is a B picture displayed before the final P picture.
    for index in cut.frameCount()
    {
        var expected, actual: PlanarFrame
        expect whole.decodeFramePlanesInto(ref expected, index)
        expect cut.decodeFramePlanesInto(ref actual, index)
        if index == 1
        {
            doubleTopField(ref expected)
        }

        Swag.require(isSamePicture(expected, actual))
    }
}

// The same pictures from a transport stream, where each field is an access unit with its own
// delimiter and time.
#test
{
    checkStreamDigest("jvt-ts-hcaff1-hhi.ts", 10, "42c3043b9c15d0241d6280cbcb6c88817b65929b7b0f219517b1ac13ff7ef65f")
    checkStreamDigest("jvt-ts-capama3-sand-f-start.ts", 3, "09b336afdf68acc2b11ea0b602f3b1c3afc420a9bf6a5190897f14adbcc06fbc")
}

// A capture that ends between two fields leaves the unfinished frame out. The second field of the
// second frame is the fourth packet that starts a picture.
#test
{
    const PacketSize = 188_u64
    let bytes  = expect File.readAllBytes(videoFixturePath("jvt-ts-hcaff1-hhi.ts"))
    var end    = 0_u64
    var starts = 0_u32
    for
    {
        if bytes[end + 1] == 0x41 and bytes[end + 2] == 1
        {
            starts += 1
            if starts == 4
            {
                break
            }
        }

        end += PacketSize
    }

    var reader = expect Reader.openMemory("cut.ts", bytes.toSlice()[until end])
    Swag.require(reader.frameCount() == 1)
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, 0)
}

// Containers that store each field as a sample of its own still show one picture per frame, at the
// times of the frames. The Matroska file starts some clusters on the second field of a frame.
#test
{
    checkStreamDigest("jvt-fields-hcaff1-hhi.mp4", 10, "42c3043b9c15d0241d6280cbcb6c88817b65929b7b0f219517b1ac13ff7ef65f")
    checkStreamDigest("jvt-fields-hcaff1-hhi-fragmented.mp4", 10, "42c3043b9c15d0241d6280cbcb6c88817b65929b7b0f219517b1ac13ff7ef65f")

    var fragmented = expect Reader.open(videoFixturePath("jvt-fields-hcaff1-hhi-fragmented.mp4"))
    Swag.require(fragmented.frameRate().framesPerSecond() == 25)
    Swag.require(Math.abs(fragmented.durationInSeconds() - 0.4) < 1e-9)
    for name in ["jvt-fields-hcaff1-hhi.mp4", "jvt-fields-hcaff1-hhi-fragmented.mp4", "jvt-fields-hcaff1-hhi-twice.mkv"]
    {
        var reader = expect Reader.open(videoFixturePath(name))
        var picture: PlanarFrame
        for index in 10_u64
        {
            expect reader.decodeFramePlanesInto(ref picture, index)
            Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 1e-6)
        }

        Swag.require(reader.syncFrameAt(0) == 0)
        Swag.require(reader.syncFrameAt(1) == 10)
    }
}

// A sample whose field no other one completes is a frame too. No picture predicts from the two that
// lose a field here, so the others are intact.
#test
{
    var whole = expect Reader.open(videoFixturePath("jvt-fields-hcaff1-hhi.mp4"))
    var cut   = expect Reader.open(videoFixturePath("jvt-fields-hcaff1-hhi-lone.mp4"))
    Swag.require(cut.frameCount() == 10)
    for index in [5_u64, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
    {
        var expected, actual: PlanarFrame
        expect whole.decodeFramePlanesInto(ref expected, index)
        expect cut.decodeFramePlanesInto(ref actual, index)
        if index == 1 or index == 5
        {
            doubleTopField(ref expected)
        }

        Swag.require(isSamePicture(expected, actual))
        Swag.require(Math.abs(cut.frameTimestamp(index) - whole.frameTimestamp(index)) < 1e-6)
    }
}

// Frames stay whole from a Matroska index that reads clusters as they are needed, and all at once.
#test
{
    const Digest = "53db1393c2e3f892df18a5a41e4274ad31ba4afe1f4bb739c19fb6d745df4347"
    let path     = videoFixturePath("jvt-fields-hcaff1-hhi-twice.mkv")
    let bytes    = expect File.readAllBytes(path)
    var streamed = expect Reader.open(path)
    var resident = expect Reader.openMemory("fields.mkv", bytes.toSlice())
    Swag.require(streamed.frameRate().framesPerSecond() == 25)
    Swag.require(resident.frameRate().framesPerSecond() == 25)
    Swag.require(resident.frameCount() == 20)
    Swag.require(digestPictures(ref streamed, 20) == Digest)
    Swag.require(digestPictures(ref resident, 20) == Digest)
    Swag.require(streamed.frameCount() == 20)

    // Every frame repeats ten frames later, whichever side a seek comes from.
    var expected, actual: PlanarFrame
    for index in [13_u64, 3, 17, 10, 9, 19, 0, 14]
    {
        expect resident.decodeFramePlanesInto(ref expected, index)
        expect streamed.decodeFramePlanesInto(ref actual, (index + 10) % 20)
        Swag.require(isSamePicture(expected, actual))
        expect streamed.decodeFramePlanesInto(ref actual, index)
        Swag.require(isSamePicture(expected, actual))
    }

    // A key picture read alone still needs both of its fields.
    let key   = expect streamed.decodeKeyPicture(0.5)
    let first = expect resident.decodeFrame(10)
    Swag.require(Slice.equals(key.pixels.toSlice(), first.pixels.toSlice()))
}

// The two fields of a frame given to the decoder as two pictures are refused: neither is a frame.
// The same samples decode once the second one is known to complete the first.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("jvt-hpcvfl-brcm-a-start.h264"))
    var source = ByteSource.openMemory(bytes.toSlice())
    var reader:  H264.AnnexBReader
    let decoder: IDecoder = ref reader
    discard expect decoder.open(ref source)

    // Find where the second field of the first frame starts.
    var scanner: AnnexBScanner
    expect scanner.open(ref source)
    var unit: AnnexBNal
    var slices = 0_u32
    while slices < 2 and expect scanner.next(ref source, ref unit)
    {
        let kind = bytes[unit.payload] & 31
        if kind == 1 or kind == 5
        {
            slices += 1
        }
    }

    let whole = reader.stream.frames[0]
    let split = unit.start - whole.offset
    var expected, actual: PlanarFrame
    expect reader.stream.IPictureDecoder.decodeNextPlanes(ref source, ref expected)

    var joined: Array!{SampleEntry}
    joined.add({offset: whole.offset, size: split, isSync: true, fieldOffset: unit.start, fieldSize: whole.size - split})
    expect reader.stream.replaceFrames(#move joined)
    expect reader.stream.IPictureDecoder.decodeNextPlanes(ref source, ref actual)
    Swag.require(isSamePicture(expected, actual))

    var apart: Array!{SampleEntry}
    apart.add({offset: whole.offset, size: split, isSync: true})
    apart.add({offset: unit.start, size: whole.size - split, presentationTime: 1})
    expect reader.stream.replaceFrames(#move apart)
    var rejected: Swag.Error
    for _ in 2
    {
        discard catch reader.stream.IPictureDecoder.decodeNextPlanes(ref source, ref actual) into rejected
        if rejected.value() != null
        {
            break
        }
    }

    Swag.require(rejected.value() is UnsupportedFormatError)
}

// Decodes a stream in order, then pictures on both sides of each other, and requires the same ones.
func checkSeeks(name: string)
{
    var ordered = expect Reader.open(videoFixturePath(name))
    var seeking = expect Reader.open(videoFixturePath(name))
    let count   = ordered.frameCount()
    var pictures: Array!{PlanarFrame}
    pictures.resize(count)
    for index in count
    {
        expect ordered.decodeFramePlanesInto(ref pictures[index], index)
    }

    // A step prime to the count visits every picture, forward and backward.
    var picture: PlanarFrame
    for step in [7_u64, count - 5]
    {
        for turn in count
        {
            let index = (turn * step + 3) % count
            expect seeking.decodeFramePlanesInto(ref picture, index)
            Swag.require(picture.width == pictures[index].width and picture.height == pictures[index].height)
            Swag.require(isSamePicture(picture, pictures[index]))
        }
    }

    for index in [count - 1, count / 2]
    {
        var fresh = expect Reader.open(videoFixturePath(name))
        expect fresh.decodeFramePlanesInto(ref picture, index)
        Swag.require(isSamePicture(picture, pictures[index]))
    }
}

// Parameter sets that change between sequences. The second stream changes the size, the chroma
// format and the entropy coding of its pictures too, and returns to the first ones.
#test
{
    checkStreamDigest("fate-sps-reorder-transition.h264", 60, "1037fe81d218883c0ee39ffeb9d186fbfbbc0a41b187657e5863275089a85018")
    checkSeeks("fate-sps-reorder-transition.h264")
    checkStreamDigest("ffmpeg-h264-annexb-resized.h264", 30, "45a59c3edb89d4d86ef5c702b6b9ce3804b811da27c7aa3e8cc2d9092b4d2b6b")
    checkSeeks("ffmpeg-h264-annexb-resized.h264")

    var reader  = expect Reader.open(videoFixturePath("ffmpeg-h264-annexb-resized.h264"))
    var picture: PlanarFrame
    let indexes = [8_u64, 9, 17, 21]
    let widths  = [96_u32, 64, 66, 96]
    let heights = [64_u32, 80, 50, 64]
    for index, at in indexes
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        Swag.require(picture.width == widths[at] and picture.height == heights[at])
        let image = expect reader.decodeFrame(index)
        Swag.require(image.width == widths[at] and image.height == heights[at])
    }
}

// Decodes a copy of a stream with some bits flipped and, one time in two, its end missing. Every
// picture may fail, and none may do worse.
func decodeDamagedCopy(bytes: [..] const u8, turn: u64)
{
    var damaged: Array!{u8}
    damaged.add(bytes[until bytes.count - (turn & 1 ? turn * 331 % bytes.count : 0)])
    for hit in 6_u64
    {
        let at = (turn * 7919 + hit * 2657) % damaged.count
        damaged[at] ^= cast(u8, 1 << ((turn + hit) & 7))
    }

    var picture: PlanarFrame
    var reader:  Reader
    reader = catch Reader.openMemory("damaged.h264", damaged.toSlice()) orelse {}
    for index in reader.isOpen() ? reader.frameCount() : 0_u64
    {
        catch reader.decodeFramePlanesInto(ref picture, index)
    }
}

// Damaged and truncated copies of a stream that changes its sets fail, or decode something.
#test
{
    let bytes = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-resized.h264"))
    for turn in 48_u64
    {
        decodeDamagedCopy(bytes.toSlice(), turn)
    }
}

// Frame numbers the stream skips stand for references of their own, which push older ones out.
#test
{
    checkStreamDigest("jvt-mr4-tandberg-c-start.h264", 32, "61e30607e2d25130dd9cbdebcab95a612dbb6a172f3dc47a5901e87f1afc77f3")
    checkSeeks("jvt-mr4-tandberg-c-start.h264")
}

// Field pictures in two slices, whose loop filter stops at the edges of the slices.
#test
{
    checkStreamDigest("fate-slice2-field-aurora4.h264", 50, "2bc3dda459cf300e312b1db8a78d0bc0615f98093671890eb77d6f9113cfd42b")
}

// 4:4:4 blocks of the 8x8 transform beside raw macroblocks, whose samples count as coded.
#test
{
    checkStreamDigest("ffmpeg-h264-bypass-444-pcm-8x8.h264", 2, "3b123096cae2e0f4556f2cd838efea23123a2f3eeb1dab92b6f864b53c4cece8")
}

// The mistakes of older encoders: lossless 8x8 blocks predicted from unfiltered neighbors, which
// the x264 build in the stream announces, and coded flags that ignore neighbors with the 4x4
// transform, which only the first picture shows.
#test
{
    checkStreamDigest("ffmpeg-h264-bypass-old-x264.h264", 2, "b7d35a8558d3610931320a67aeb659d46e3f88c687d45b32a155eaa153dabcd9")
    checkStreamDigest("fate-444-legacy-flags-start.h264", 12, "8cb192f26c7dedad487ebd55ff55004b18b8f5a3266ae3085fc1e513e5bf1db5")
    checkSeeks("fate-444-legacy-flags-start.h264")
}

// A first sample its container wrongly marks as a clean start. The pictures before the next mark
// lost their references with the file they were cut from, and show the picture of that mark.
#test
{
    checkStreamDigest("ffmpeg-h264-marked-nonkey-start.mp4", 12, "5d2b3c64f815b8a239bd5316aa06c65e3c127d3697dfe26ed38037f95d732d4a")
}

// Samples of nine and ten bits, rounded to eight in the planar output. The files are intra pictures
// in 4:2:2 with both entropy coders, the pictures of a nine-bit stream, field pairs, adaptive
// frames with weighted prediction, and the 4:4:4 tools.
#test
{
    checkStreamDigest("jvt-hi422fr13-sony-b.h264", 5, "85b9ca17f610249c8203bd3331c94b49245b3695b8df8dc9fd5039d13bbb716d")
    checkStreamDigest("jvt-hi422fr6-sony-a.h264", 5, "195ad71dbcfd3f1fbea5409b0592acbe1bc4fb346128c4cc61b34716cd620a07")
    checkStreamDigest("fate-9bit-cabac-start.h264", 4, "f632ece4c83fb245fad23ef59c8dc860192b525faf82a1a96e7a683994af97ab")
    checkStreamDigest("jvt-10bit-hcaff1-hhi.h264", 10, "2deb20551dd81d9ed8e83b663653c9df262042b83c745216af218ad257e4b08d")
    checkStreamDigest("ffmpeg-h264-10bit-444-cavlc.h264", 6, "3a42cea1dd9d30df4489048b4c4ac5d863ece924fa22776816b828938d02f395")
}

// Lossless and raw macroblocks of ten-bit samples.
#test
{
    checkStreamDigest("ffmpeg-h264-10bit-444-bypass.h264", 3, "76b621471cbf12de290fb2b7417cb0f1cbabe2c5998704d9166134ac661c0aa6")
    checkStreamDigest("ffmpeg-h264-10bit-pcm-cabac.h264", 2, "bb63f2afb0de677e491862a2aee3d2d32969cd8b0c924d2dde1902c1060a7029")
    checkStreamDigest("ffmpeg-h264-10bit-pcm-cavlc.h264", 2, "bb63f2afb0de677e491862a2aee3d2d32969cd8b0c924d2dde1902c1060a7029")
}

// Ten-bit pictures are the same ones in every container, and on both sides of a seek.
#test
{
    const Digest = "346b733e70dfec9b0a2ab49ab1571e066002e0bb9d7d8ccef909dc1981205b88"
    checkStreamDigest("ffmpeg-h264-10bit-mbaff-cabac.h264", 10, Digest)
    checkStreamDigest("ffmpeg-h264-10bit-mbaff-cabac.mp4", 10, Digest)
    checkStreamDigest("ffmpeg-h264-10bit-mbaff-cabac.ts", 10, Digest)
    checkSeeks("ffmpeg-h264-10bit-mbaff-cabac.h264")

    let bytes    = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-10bit-mbaff-cabac.mkv"))
    var resident = expect Reader.openMemory("deep.mkv", bytes.toSlice())
    Swag.require(digestPictures(ref resident, 10) == Digest)

    let image = expect resident.decodeFrame(7)
    Swag.require(image.width == 96 and image.height == 80)
}

// Depths above ten bits, and planes of different depths, are refused.
#test
{
    const TenBits    = [0x6E_u8, 0x00, 0x0A, 0xA6, 0xCB, 0x21, 0xAD, 0x80, 0x88, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x01, 0x90, 0x78, 0x91, 0x32, 0x40]
    const TwelveBits = [0x6E_u8, 0x00, 0x0A, 0xA2, 0x94, 0xB2, 0x1A, 0xD8, 0x08, 0x80, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x19, 0x07, 0x89, 0x13, 0x24]
    const MixedBits  = [0x6E_u8, 0x00, 0x0A, 0xA7, 0x2C, 0x86, 0xB6, 0x02, 0x20, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x06, 0x41, 0xE2, 0x44, 0xC9]
    var sps: H264.Sps
    expect sps.parse(TenBits)
    Swag.require(sps.bitDepth == 10 and sps.qpOffset() == 12)

    var rejected: Swag.Error
    discard catch sps.parse(TwelveBits) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    discard catch sps.parse(MixedBits) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
}

// Damaged and truncated copies of ten-bit streams fail, or decode something.
#test
{
    for name in ["ffmpeg-h264-10bit-mbaff-cabac.h264", "ffmpeg-h264-10bit-444-cavlc.h264", "jvt-10bit-hcaff1-hhi.h264"]
    {
        let bytes = expect File.readAllBytes(videoFixturePath(name))
        for turn in 12_u64
        {
            decodeDamagedCopy(bytes.toSlice(), turn)
        }
    }
}

// Slice groups of every map type, whose slices come in any order. The raw macroblocks show where each
// map puts its groups, and the predicted ones that the loop filter crosses them.
#test
{
    checkStreamDigest("h264-raw-slice-groups.h264", 14, "4fb11bd193eef49f4d3872ce25062418667fd424a8f5c6d7cdd376e527598059")
    checkStreamDigest("ffmpeg-h264-slice-groups.h264", 21, "9f5c7519760c1e6ac67640366ac86c6471155a2f317f3478a9d399abc9b1b3a1")
    checkSeeks("ffmpeg-h264-slice-groups.h264")
    checkStreamDigest("jvt-fm2-sva-b.h264", 17, "d9763c459178e046b1a06da29a8cec9ccf486111bf7d4449c611fcb24c3c9631")
    checkStreamDigest("jvt-fm2-sva-c.h264", 17, "6bac98e83251baa84ae611fb319890510bfe9e7089a9f65d1afd7351c247dbf7")
    checkSeeks("jvt-fm2-sva-c.h264")
}

// A slice group takes one macroblock of a field at a time, and two of a frame that could have been
// coded as fields.
#test
{
    checkStreamDigest("h264-raw-slice-groups-fields.h264", 9, "1e6824d503b48b2ab83f07569a0552d7b912c3c223d490a05245cd2dae382bb0")
    checkStreamDigest("h264-raw-slice-groups-pairs.h264", 4, "4dd3e446b5210ad554a6c228ef464ffa7ed0197c2a640a9ca72eb085822c375b")
    checkStreamDigest("ffmpeg-h264-slice-groups-pairs.h264", 5, "c0ff90e9d979f961cf0cc0819502237cbe337cb434cd656b0a22ff24ee7e26f1")
}

// The inter macroblocks of SP slices quantize their prediction with their residual.
#test
{
    checkStreamDigest("jvt-sp1-bt-a-start.h264", 40, "7a70dbeaf048b6d4bac47af922a8e575fdc2600bc47860eb7af8b69058ff262a")
    checkStreamDigest("jvt-sp2-bt-b-start.h264", 60, "693f9b4e5610a673364b7625335fd3183ae7c6628667f919c2358e0044e941d2")
    checkSeeks("jvt-sp1-bt-a-start.h264")
}

// The same level, in the first block of a flat picture, changes the picture when it joins the
// quantized prediction and vanishes when it joins the prediction before that.
#test
{
    var reader = expect Reader.open(videoFixturePath("h264-sp-secondary.h264"))
    var picture: PlanarFrame
    let first  = [135_u8, 130]
    for value, turn in first
    {
        expect reader.decodeFramePlanesInto(ref picture, turn * 2 + 1)
        Swag.require(picture.luma[0] == value and picture.luma[3] == value)
        Swag.require(picture.luma[4] == 130 and picture.luma.back() == 130)
        Swag.require(picture.chromaB[0] == 128 and picture.chromaR[0] == 128)
    }
}

// Slices that carry their residual apart, whole, without its inter part, and with intra blocks that
// must not depend on that part.
#test
{
    checkStreamDigest("fate-data-partitioning.h264", 10, "e683a4f01a3de3e79f0fe9c0c8b646d6dee8be38a2ae60d34a4b397bc4ee0c5f")
    checkStreamDigest("fate-data-partitioning-ab.h264", 10, "2fbd2482dbf336ddad0cc6dad39dfef9d141f32143e6cad4256291d7d627b195")
    checkStreamDigest("fate-data-partitioning-cip.h264", 10, "040e0775fc11d865a92ef18388132b8933138b22b574f7a759c4a1e9a31227d5")
    checkSeeks("fate-data-partitioning.h264")
}

// Raw macroblocks keep their samples in the partition of intra residuals.
#test
{
    checkStreamDigest("h264-raw-partitions.h264", 2, "414dd0d15ea81093e5173759375ced872e112f78595accf6916ab6e627fcd814")
}

// The base view of multiview streams, whose other view has sets and slices of its own.
#test
{
    checkStreamDigest("fate-mvc-2view.h264", 16, "5a37bf9a83797089e23ee5862d3b816cdcc118f7f2020b49527f18fa351dd2df")
    checkStreamDigest("fate-mvc-2view-field.h264", 8, "2832af673463a18b8f70f6a2f5f34c5e456f313bb3b685b4ecee913eba261f6d")
    checkSeeks("fate-mvc-2view.h264")
}

// Direct prediction in separate colour planes reads the motion of the same plane.
#test
{
    checkStreamDigest("ffmpeg-h264-separate-planes-cavlc-b.h264", 9, "56b7d7db882ce94fccb88b15a4aa5c3d6c7f03c71f49c44b88e3acd8c3c6cd21")
    checkStreamDigest("ffmpeg-h264-separate-planes-cabac-b.h264", 12, "440f3631eed0a0c427ef5bbea1529e6a75ed27ad40937bc628d2492d5c1f6125")
    checkSeeks("ffmpeg-h264-separate-planes-cavlc-b.h264")
    checkSeeks("ffmpeg-h264-separate-planes-cabac-b.h264")
}

// Each plane of an interlaced picture chooses the kind of its macroblock pairs, and its fields
// predict from the same plane of others.
#test
{
    checkStreamDigest("ffmpeg-h264-separate-planes-pairs-cabac.h264", 8, "144578405fb326ff32970189c442d5d6c962b5dfee8bb7f945ae24b7c6fbd1ea")
    checkStreamDigest("ffmpeg-h264-separate-planes-pairs-cavlc.h264", 8, "6508a63cee2b600d1400d083a3dc9233090fc86f521ed4e5921b5be1daa9dc84")
    checkStreamDigest("h264-separate-planes-fields.h264", 3, "dfd8b3ee78b1eb9eb131ea57551697d8e9d5db584db1c6bf759a9a7ed5577512")
    checkSeeks("ffmpeg-h264-separate-planes-pairs-cabac.h264")
}

// Damaged and truncated copies of these streams fail, or decode something.
#test
{
    for name in ["ffmpeg-h264-slice-groups.h264",
                 "h264-raw-slice-groups.h264",
                 "jvt-fm2-sva-c.h264",
                 "fate-data-partitioning-cip.h264",
                 "ffmpeg-h264-separate-planes-cabac-b.h264",
                 "ffmpeg-h264-slice-groups-pairs.h264",
                 "ffmpeg-h264-separate-planes-pairs-cabac.h264",
                 "ffmpeg-h264-separate-planes-pairs-cavlc.h264",
                 "h264-separate-planes-fields.h264",
                 "h264-raw-partitions.h264",
                 "h264-sp-secondary.h264",
                 "jvt-sp2-bt-b-start.h264"]
    {
        let bytes = expect File.readAllBytes(videoFixturePath(name))
        for turn in 12_u64
        {
            decodeDamagedCopy(bytes.toSlice(), turn)
        }
    }
}

// A picture that lost its first slice fails, and the pictures before it do not.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-lost-first-slice.h264"))
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, 1)

    var rejected: Swag.Error
    discard catch reader.decodeFramePlanesInto(ref picture, 2) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// The mistakes of older encoders are found in a sequence that follows one of another profile, in
// stream order and after a seek.
#test
{
    var bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-h264-annexb-no-vui.h264"))
    let legacy = expect File.readAllBytes(videoFixturePath("fate-444-legacy-flags-start.h264"))
    bytes.add(legacy.toSlice())

    var alone   = expect Reader.open(videoFixturePath("fate-444-legacy-flags-start.h264"))
    var ordered = expect Reader.openMemory("joined.h264", bytes.toSlice())
    var seeking = expect Reader.openMemory("joined.h264", bytes.toSlice())
    let first   = ordered.frameCount() - alone.frameCount()
    var expected, picture: PlanarFrame
    for index in ordered.frameCount()
    {
        expect ordered.decodeFramePlanesInto(ref picture, index)
        if index >= first
        {
            expect alone.decodeFramePlanesInto(ref expected, index - first)
            Swag.require(isSamePicture(picture, expected))
        }
    }

    expect seeking.decodeFramePlanesInto(ref picture, ordered.frameCount() - 1)
    Swag.require(isSamePicture(picture, expected))
}

// The transform of damaged levels wraps instead of leaving the type.
#test
{
    var levels: [4] s16 = [32767, 32767, 32767, 32767]
    H264.hadamard2x2!{s16}(ref levels[0])
    Swag.require(levels[0] == -4 and levels[1] == 0 and levels[2] == 0 and levels[3] == 0)
}

// Requires that a picture set is refused as invalid.
func requireBrokenSet(payload: [..] const u8, sps: *H264.Sps)
{
    var pps:      H264.Pps
    var rejected: Swag.Error
    discard catch pps.parse(payload, sps) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// Maps that do not fit the picture and quantizers out of range are refused.
#test
{
    // Picture sets for 12 macroblocks: a rectangle that ends one macroblock after the picture, one
    // that ends before it starts, a map one macroblock short, nine groups, and a map type of 7.
    const Rectangle  = [0xC4_u8, 0xCC, 0x37, 0x1E, 0x40]
    const Reversed   = [0xC4_u8, 0xCE, 0x6C, 0x79]
    const ShortMap   = [0xC4_u8, 0x71, 0x6A, 0xAB, 0x1E, 0x40]
    const ManyGroups = [0xC1_u8, 0x2B, 0x1E, 0x40]
    const UnknownMap = [0xC4_u8, 0x23, 0x1E, 0x40]
    const Valid      = [0xC4_u8, 0xCC, 0x33, 0x1E, 0x40]

    var sps: H264.Sps
    sps.mbWidth      = 4
    sps.mbHeight     = 3
    sps.frameMbsOnly = true

    var pps: H264.Pps
    expect pps.parse(Valid, ref sps)
    Swag.require(pps.groups.count == 2)

    requireBrokenSet(Rectangle, ref sps)
    requireBrokenSet(Reversed, ref sps)
    requireBrokenSet(ShortMap, ref sps)
    requireBrokenSet(ManyGroups, ref sps)
    requireBrokenSet(UnknownMap, ref sps)

    // A picture QP near the largest 32-bit value, and a chroma offset of 13.
    const HugeQp       = [0xCE_u8, 0x00, 0x00, 0x00, 0x00, 0x7F, 0xFF, 0xFF, 0xFF, 0x72]
    const ChromaOffset = [0xCE_u8, 0x30, 0xD4, 0x80]
    requireBrokenSet(HugeQp, ref sps)
    requireBrokenSet(ChromaOffset, ref sps)

    // The map of a stream that can code fields covers the macroblocks of one field.
    sps.frameMbsOnly = false
    requireBrokenSet(Valid, ref sps)
    sps.mbHeight = 6
    expect pps.parse(Valid, ref sps)
}
