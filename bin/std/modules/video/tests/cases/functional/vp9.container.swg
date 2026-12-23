#global private

using Core, Core.Errors, Pixel

const PictureWidth  = 79_s32
const PictureHeight = 53_s32

// Frame marker, display flag and sync code of a displayed Profile 0 key picture.
const KeyStart = [0x82_u8, 0x49, 0x83, 0x42]

// CRC-32 values of the Y, Cb and Cr planes FFmpeg 6.1.1 decodes from the eight key pictures.
const KeyPictures: [8] [3] u32 = [
    [0x4A624812_u32, 0xC248C419, 0xB0D29EC2], [0x31353F09, 0xD3AFE466, 0x67B0DD7A],
    [0xB9E729D5, 0x67E8A8EB, 0x8BF4A2DC], [0x6276FB96, 0x931E5A22, 0xC3F98176],
    [0xDB76DD76, 0x2825AEB6, 0x02D2390A], [0xB5B42C36, 0x55BAF853, 0x657D70AD],
    [0xE111DF48, 0x206C6ECB, 0x46F4F003], [0xFD744585, 0x794752CB, 0xD5385602]]

// Decodes one displayed picture and compares its geometry, planes and presentation time.
func checkPicture(reader: *Reader, picture: *PlanarFrame, rank: u64, crc: [3] u32, seconds: f64, matrix = YuvMatrix.Bt601)
{
    expect reader.decodeFramePlanesInto(picture, rank)
    Swag.require(picture.isValid() and picture.width == PictureWidth and picture.height == PictureHeight)
    Swag.require(picture.strideLuma == 79 and picture.strideChroma == 40 and picture.chromaHeight() == 27)
    Swag.require(picture.studioRange and picture.matrix == matrix)
    Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == crc[0])
    Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == crc[1])
    Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == crc[2])
    Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), seconds, 0.000001))
}

func readFixture(name: string)->Array!{u8} => expect File.readAllBytes(videoFixturePath(name))

// Returns the position of the first occurrence of `pattern`, which must be there.
func findBytes(bytes, pattern: [..] const u8)->u64
{
    let position = Slice.findSubslice(bytes, pattern)
    Swag.require(position != Swag.U64.Max)
    return position
}

func openError(name: string, bytes: Array!{u8}, message: string)->bool
{
    var outcome: Swag.Error
    discard catch Reader.openMemory(name, bytes.toSlice(), pictureOnly: true) into outcome
    return hasMessage(ref outcome, message)
}

func decodeError(reader: *Reader, rank: u64, message: string)->bool
{
    var outcome: Swag.Error
    var picture: PlanarFrame
    discard catch reader.decodeFramePlanesInto(ref picture, rank) into outcome
    return hasMessage(ref outcome, message)
}

func hasMessage(outcome: *Swag.Error, message: string)->bool
{
    let error = outcome.value()
    if error is InvalidFormatError
    {
        return cast(*const InvalidFormatError, unwrap error.buffer).message == message
    }

    if error is UnsupportedFormatError
    {
        return cast(*const UnsupportedFormatError, unwrap error.buffer).message == message
    }

    return false
}

// The file index seeks across clusters, and the Opus track keeps its own timeline.
#test
{
    let path = videoFixturePath("vp9-keyframes.webm")
    Swag.require(Reader.canOpen(path) and Matroska.probeTrackSupport(readFixture("vp9-keyframes.webm").toSlice()) == .Picture)
    var reader = expect Reader.open(path)
    Swag.require(reader.streamInfo().codecName == "VP9" and reader.hasPlanarFrames())
    Swag.require(reader.width() == PictureWidth and reader.height() == PictureHeight)
    Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))

    var picture: PlanarFrame
    for rank in [7_u64, 0, 5, 1, 6, 2, 2, 4, 3]
    {
        checkPicture(ref reader, ref picture, rank, KeyPictures[rank], cast(f64, rank) / 25)
    }

    Swag.require(reader.frameCount() == KeyPictures.count and reader.frameAtTime(0.19) == 4)
    let preview   = expect reader.decodeKeyPicture(0.17)
    let displayed = expect reader.decodeFrame(4)
    Swag.require(Slice.equals(preview.pixels.toSlice(), displayed.pixels.toSlice()))

    var tries = 0
    while reader.audioTrackCount() == 0 and tries < 1000
    {
        Threading.Thread.sleep(1_ms)
        tries += 1
    }

    Swag.require(reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Opus and sound.sampleRateHz() == 48_000)
    Swag.require(sound.numChannels() == 1 and sound.sampleFrameCount() == 15_360)
}

// A memory source decodes forward, and packed output converts the same planes.
#test
{
    let bytes  = readFixture("vp9-keyframes.webm")
    var reader = expect Reader.openMemory("keyframes.webm", bytes.toSlice(), pictureOnly: true)
    Swag.require(reader.frameCount() == KeyPictures.count)
    var picture: PlanarFrame
    for rank in KeyPictures.count
    {
        checkPicture(ref reader, ref picture, rank, KeyPictures[rank], cast(f64, rank) / 25)
    }

    var expected: Image
    picture.view().convertToRgb(ref expected)
    let packed = expect reader.decodeFrame(KeyPictures.count - 1)
    Swag.require(Slice.equals(packed.pixels.toSlice(), expected.pixels.toSlice()))
}

// Hidden pictures stand alone in a block or before the displayed picture of a superframe, and
// one-byte packets show a hidden or an earlier picture. Only displayed pictures have a rank, and
// the track's BT.709 declaration covers pictures that name no matrix.
#test
{
    const Coded = [0_u64, 2, 3, 4, 6, 7, 7]
    const Times = [0.0, 0.04, 0.12, 0.16, 0.24, 0.28, 0.32]
    let path   = videoFixturePath("vp9-hidden.webm")
    let bytes  = readFixture("vp9-hidden.webm")
    var memory = expect Reader.openMemory("hidden.webm", bytes.toSlice(), pictureOnly: true)
    Swag.require(memory.frameCount() == Coded.count)
    Swag.require(Math.isEqualEpsilon(memory.durationInSeconds(), 0.36, 0.000001))
    var picture: PlanarFrame
    for rank in Coded.count
    {
        checkPicture(ref memory, ref picture, rank, KeyPictures[Coded[rank]], Times[rank], .Bt709)
    }

    // Rank 2 shows a key hidden in the block before it. The last packet only repeats a picture.
    for rank in 6_u64
    {
        Swag.require(memory.syncFrameAt(rank) == rank)
    }

    Swag.require(memory.syncFrameAt(6) == Coded.count)
    Swag.require(memory.frameAtTime(0.10) == 1 and memory.frameAtTime(0.23) == 3)

    var file = expect Reader.open(path, pictureOnly: true)
    for rank in [6_u64, 2, 0, 3, 5, 1, 4, 6]
    {
        checkPicture(ref file, ref picture, rank, KeyPictures[Coded[rank]], Times[rank], .Bt709)
    }

    Swag.require(file.frameCount() == Coded.count)
    let preview   = expect file.decodeKeyPicture(0.17)
    let displayed = expect file.decodeFrame(3)
    Swag.require(Slice.equals(preview.pixels.toSlice(), displayed.pixels.toSlice()))
}

// Packets regain the bytes their writer took off before they are classified and decoded.
#test
{
    var reader = expect Reader.open(videoFixturePath("vp9-stripped.webm"), pictureOnly: true)
    var picture: PlanarFrame
    for rank in [3_u64, 1, 0, 2]
    {
        checkPicture(ref reader, ref picture, rank, KeyPictures[rank], cast(f64, rank) / 25)
    }

    Swag.require(reader.frameCount() == 4)
}

// Pictures of other profiles keep their layout, and samples above eight bits are rounded. The CRC-32
// values cover the Y, Cb and Cr planes that libvpx decodes, rounded the same way.
#test
{
    const DeepPictures = [
        [0x2163D7A5_u32, 0xA5860700, 0x8D103293], [0x1EA9B949, 0x149E3010, 0x95DA75A2],
        [0x3ACC6597, 0x6E601F1F, 0x8E8D6E26], [0x6FC84F11, 0x06C9FBE4, 0x06F71DA6],
        [0xD6E63284, 0x9048DC98, 0xC97943B1], [0x199E7BD6, 0x978C01CB, 0x239ADCBB],
        [0xB96E08AC, 0x539299DE, 0x1811F34B], [0x21DE9FE1, 0x958BA157, 0x4D1723A5]]
    const WidePictures = [
        [0xBD08389F_u32, 0x6A32AFB7, 0x1473F107], [0x15427FB8, 0xD63E417E, 0xEE7018DA],
        [0xD55F0A39, 0x689B32B5, 0xFBCF63EE], [0x71AC9512, 0xFFB774ED, 0x8A7C7B3C],
        [0x9D00DF4F, 0x1A58AD8B, 0x4F3C455C], [0x07D2DC5D, 0xF90B726A, 0x0E610522],
        [0x9385A750, 0x55364CE9, 0xA636EFF6], [0xAB5AE241, 0x1A8E77D4, 0x1769F937]]

    func check(name: string, pictures: [8] [3] u32, chromaHeight: s32)
    {
        var reader = expect Reader.open(videoFixturePath(name), pictureOnly: true)
        Swag.require(reader.hasPlanarFrames())
        var picture: PlanarFrame
        for rank in [7_u64, 0, 1, 2, 5, 3, 4, 6]
        {
            expect reader.decodeFramePlanesInto(ref picture, rank)
            Swag.require(picture.isValid() and picture.width == 98 and picture.height == 74)
            Swag.require(picture.strideChroma == 49 and picture.chromaHeight() == chromaHeight)
            Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == pictures[rank][0])
            Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == pictures[rank][1])
            Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == pictures[rank][2])
        }

        var expected: Image
        picture.view().convertToRgb(ref expected)
        let packed = expect reader.decodeFrame(6)
        Swag.require(reader.frameCount() == pictures.count)
        Swag.require(Slice.equals(packed.pixels.toSlice(), expected.pixels.toSlice()))
    }

    check("vp9-deep.webm", DeepPictures, 37)
    check("vp9-422.mp4", WidePictures, 74)
}

// The optional WebM codec features reject an unknown profile before the first picture is read.
#test
{
    var bytes    = readFixture("vp9-hidden.webm")
    let features = findBytes(bytes.toSlice(), [1_u8, 1, 0, 2, 1, 10, 3, 1, 8])
    bytes[features + 2] = 4
    Swag.require(openError("reserved.webm", bytes, "video decoder does not support VP9 profile 4"))

    // A list that ends inside a feature or names unknown ones declares nothing.
    let nothing: [..] const u8 = []
    let undeclared = Vp9.readCodecFeatures(nothing)
    Swag.require(undeclared.profile == 0 and undeclared.bitDepth == 8)
    Swag.require(Vp9.readCodecFeatures([1_u8, 1]).profile == 0)
    let known = Vp9.readCodecFeatures([9_u8, 2, 1, 1, 1, 1, 3, 3, 1, 12, 4, 1])
    Swag.require(known.profile == 3 and known.bitDepth == 12)
}

// A damaged packet keeps its rank and fails alone.
#test
{
    var bytes  = readFixture("vp9-keyframes.webm")
    var offset = findBytes(bytes.toSlice(), KeyStart)
    for 3
    {
        offset += 1
        offset += findBytes(bytes.toSlice()[offset to], KeyStart)
    }

    bytes[offset] = 0
    var reader = expect Reader.openMemory("damaged.webm", bytes.toSlice(), pictureOnly: true)
    Swag.require(reader.frameCount() == KeyPictures.count)
    var picture: PlanarFrame
    checkPicture(ref reader, ref picture, 2, KeyPictures[2], 0.08)
    Swag.require(decodeError(ref reader, 3, "VP9 packet has an invalid frame marker"))
    checkPicture(ref reader, ref picture, 4, KeyPictures[4], 0.16)
}

// Classic MP4 tables index the same packets.
#test
{
    let path = videoFixturePath("vp9-keyframes.mp4")
    Swag.require(Reader.tryDetectFormat(readFixture("vp9-keyframes.mp4").toSlice()))
    var reader = expect Reader.open(path)
    Swag.require(reader.streamInfo().codecName == "VP9" and reader.hasPlanarFrames())
    Swag.require(reader.width() == PictureWidth and reader.height() == PictureHeight)
    Swag.require(reader.frameCount() == KeyPictures.count)
    var picture: PlanarFrame
    for rank in [0_u64, 1, 2, 7, 3, 6, 4, 5, 5]
    {
        checkPicture(ref reader, ref picture, rank, KeyPictures[rank], cast(f64, rank) / 25)
        Swag.require(reader.syncFrameAt(rank) == rank)
    }

    var expected: Image
    picture.view().convertToRgb(ref expected)
    let packed = expect reader.decodeFrame(5)
    Swag.require(Slice.equals(packed.pixels.toSlice(), expected.pixels.toSlice()))
}

// Pictures without a matrix of their own take the configuration's, which `colr` overrides.
#test
{
    const MatrixOffset = 13_u64
    var bytes  = readFixture("vp9-keyframes.mp4")
    let record = findBytes(bytes.toSlice(), "vpcC")
    let cases  = [{code: 1_u8, matrix: YuvMatrix.Bt709}, {code: 6_u8, matrix: YuvMatrix.Bt601}, {code: 9_u8, matrix: YuvMatrix.Bt2020}]
    var picture: PlanarFrame
    for declared in cases
    {
        bytes[record + MatrixOffset] = declared.code
        var reader = expect Reader.openMemory("matrix.mp4", bytes.toSlice(), pictureOnly: true)
        checkPicture(ref reader, ref picture, 0, KeyPictures[0], 0, declared.matrix)
    }

    var track: Mp4.Track
    track.isVp9  = true
    track.width  = PictureWidth
    track.height = PictureHeight
    track.videoConfig.add(bytes.toSlice()[record + 4 until record + 16])
    track.colorDescription = {kind: .Nclx, matrix: 1}
    var frames: Array!{SampleEntry}
    frames.add({offset: 0, size: 1, isSync: true})
    var pictures: PictureStream
    expect Mp4.openPictures(ref pictures, ref track, frames.toSlice())
    Swag.require(pictures.vp9.output.declared.matrix == 1)
}

// Every malformed or unsupported configuration is reported when the file opens.
#test
{
    let source = readFixture("vp9-keyframes.mp4")
    let record = findBytes(source.toSlice(), "vpcC") + 4

    // Each case replaces the version, profile, packed format, matrix and initialization size.
    let cases = [
        {version: 0_u8, profile: 0_u8, format: 0x82_u8, matrix: 2_u8, extra: 0_u8, message: "MP4 VP9 configuration version is unsupported"},
        {version: 1_u8, profile: 4_u8, format: 0x82_u8, matrix: 2_u8, extra: 0_u8, message: "MP4 VP9 configuration has a reserved profile or chroma subsampling"},
        {version: 1_u8, profile: 1_u8, format: 0x88_u8, matrix: 2_u8, extra: 0_u8, message: "MP4 VP9 configuration has a reserved profile or chroma subsampling"},
        {version: 1_u8, profile: 0_u8, format: 0x86_u8, matrix: 2_u8, extra: 0_u8, message: "MP4 VP9 configuration contradicts its profile"},
        {version: 1_u8, profile: 1_u8, format: 0x82_u8, matrix: 2_u8, extra: 0_u8, message: "MP4 VP9 configuration contradicts its profile"},
        {version: 1_u8, profile: 0_u8, format: 0xA2_u8, matrix: 2_u8, extra: 0_u8, message: "MP4 VP9 configuration contradicts its profile"},
        {version: 1_u8, profile: 2_u8, format: 0xB2_u8, matrix: 2_u8, extra: 0_u8, message: "MP4 VP9 configuration contradicts its profile"},
        {version: 1_u8, profile: 0_u8, format: 0x82_u8, matrix: 0_u8, extra: 0_u8, message: "MP4 VP9 configuration declares RGB with subsampled chroma"},
        {version: 1_u8, profile: 0_u8, format: 0x82_u8, matrix: 2_u8, extra: 1_u8, message: "MP4 VP9 configuration has unexpected initialization data"}]

    for test in cases
    {
        var bytes: Array!{u8}
        bytes.add(source.toSlice())
        bytes[record]      = test.version
        bytes[record + 4]  = test.profile
        bytes[record + 6]  = test.format
        bytes[record + 9]  = test.matrix
        bytes[record + 11] = test.extra
        Swag.require(openError("configuration.mp4", bytes, test.message))
    }

    // Every other profile opens, RGB included.
    for record in [{profile: 1_u8, format: 0x86_u8, depth: 8_u8, matrix: 2_u8},
                   {profile: 2_u8, format: 0xA2_u8, depth: 10_u8, matrix: 2_u8},
                   {profile: 3_u8, format: 0xC4_u8, depth: 12_u8, matrix: 2_u8},
                   {profile: 1_u8, format: 0x86_u8, depth: 8_u8, matrix: 0_u8},
                   {profile: 3_u8, format: 0xC6_u8, depth: 12_u8, matrix: 0_u8}]
    {
        let bytes    = [1_u8, 0_u8, 0_u8, 0_u8, record.profile, 0_u8, record.format, 2_u8, 2_u8, record.matrix, 0_u8, 0_u8]
        let declared = expect Vp9.readConfigurationRecord(bytes)
        Swag.require(declared.profile == record.profile and declared.bitDepth == record.depth)
        expect declared.checkSupported()
    }

    var missing: Array!{u8}
    missing.add(source.toSlice())
    missing[record - 4] = 'f'
    Swag.require(openError("missing.mp4", missing, "MP4 VP9 sample entry has no decoder configuration"))

    var outcome: Swag.Error
    for count in 12_u64
    {
        discard catch Vp9.readConfigurationRecord(source.toSlice()[record until record + count]) into outcome
        Swag.require(hasMessage(ref outcome, "MP4 VP9 configuration is truncated"))
    }
}

// Container tables that disagree with their packets fail at the picture concerned, without
// showing one held from an earlier position.
#test
{
    let source  = readFixture("vp9-keyframes.mp4")
    let samples = findBytes(source.toSlice(), KeyStart)
    var picture: PlanarFrame

    // The first sample becomes a repeat of a stored picture, although the table marks it as a key.
    var bytes: Array!{u8}
    bytes.add(source.toSlice())
    bytes[samples] = 0x88
    var repeat = expect Reader.openMemory("repeat.mp4", bytes.toSlice(), pictureOnly: true)
    checkPicture(ref repeat, ref picture, 5, KeyPictures[5], 0.20)
    Swag.require(decodeError(ref repeat, 0, "VP9 packet marked as a key does not start with a key picture"))
    checkPicture(ref repeat, ref picture, 1, KeyPictures[1], 0.04)

    bytes[samples] = 0x80
    var hidden = expect Reader.openMemory("hidden.mp4", bytes.toSlice(), pictureOnly: true)
    Swag.require(decodeError(ref hidden, 0, "VP9 packet shows no picture at its presentation time"))
    checkPicture(ref hidden, ref picture, 1, KeyPictures[1], 0.04)

    // The visual sample entry stores its width 24 bytes after its type and reserved fields. Pictures
    // keep their coded size when it differs.
    bytes[samples] = 0x82
    let width = findBytes(bytes.toSlice(), "vp09") + 4 + 25
    Swag.require(bytes[width] == PictureWidth)
    bytes[width] = PictureWidth + 1
    var resized = expect Reader.openMemory("resized.mp4", bytes.toSlice(), pictureOnly: true)
    Swag.require(resized.width() == PictureWidth + 1)
    checkPicture(ref resized, ref picture, 0, KeyPictures[0], 0)
}

// The packet index reads only the first byte of each coded frame.
#test
{
    func check(packet: [..] const u8, showsPicture, startsWithKey: bool)
    {
        let summary = Vp9.summarizePacket(packet)
        Swag.require(summary.showsPicture == showsPicture and summary.startsWithKey == startsWithKey)
    }

    check([0x82_u8], true, true)
    check([0x80_u8], false, true)
    check([0x86_u8], true, false)
    check([0x84_u8], false, false)
    check([0x88_u8], true, false)

    // Profile 3 has a reserved bit before the flags.
    check([0xB1_u8], true, true)
    check([0xB0_u8], false, true)
    check([0xB2_u8], false, false)
    check([0xB4_u8], true, false)

    // A superframe starts with its first frame and shows whatever any of them does.
    check([0x80_u8, 0x86, 0xC1, 1, 1, 0xC1], true, true)
    check([0x84_u8, 0x82, 0xC1, 1, 1, 0xC1], true, false)
    check([0x80_u8, 0x84, 0xC1, 1, 1, 0xC1], false, true)

    // Damaged packets keep a rank that reports their error.
    let nothing: [..] const u8 = []
    check(nothing, true, false)
    check([0x02_u8], true, false)
    check([0x80_u8, 0x86, 0xC1, 1, 9, 0xC1], true, false)
}

// A superframe may show a picture and then replace every reference with a hidden one.
#test
{
    let source = readFixture("vp9-keyframes.mp4")
    let first  = findBytes(source.toSlice(), KeyStart)
    let second = first + 4 + findBytes(source.toSlice()[first + 4 to], KeyStart)
    let end    = second + 4 + findBytes(source.toSlice()[second + 4 to], KeyStart)
    let sizes  = [second - first, end - second]
    let index  = [0xC9_u8, Math.byteAt(sizes[0], 0), Math.byteAt(sizes[0], 1), Math.byteAt(sizes[1], 0), Math.byteAt(sizes[1], 1), 0xC9]

    var bytes: Array!{u8}
    bytes.add(source.toSlice()[first until end])
    bytes.add(index)

    var stream:  Vp9.Stream
    var picture: PlanarFrame
    let entry = SampleEntry{offset: 0, size: bytes.count, isSync: true}
    expect stream.open([entry], [], {}, PictureWidth, PictureHeight)

    // The last picture shown is the one of the packet.
    for hidden in [false, true]
    {
        bytes[sizes[0]] = hidden ? 0x80 : 0x82
        var media = ByteSource.openMemory(bytes.toSlice())
        stream.packets.IPictureTrack.seekTo(0)
        expect stream.IPictureDecoder.decodeNextPlanes(ref media, ref picture)
        let expected = KeyPictures[hidden ? 0 : 1]
        Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == expected[0])
        Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == expected[1])
        Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == expected[2])
    }
}

// Seeks start from the key before the picture and rebuild every reference it needs.
#test
{
    var picture: PlanarFrame

    // Both groups hold the same still picture, but each adapts its own entropy contexts.
    let bytes = readFixture("vp9-stationary.webm")
    var still = expect Reader.openMemory("stationary.webm", bytes.toSlice(), pictureOnly: true)
    Swag.require(still.frameCount() == 18)
    for rank in [17_u64, 8, 9, 10, 0, 16, 1]
    {
        expect still.decodeFramePlanesInto(ref picture, rank)
        Swag.require(still.syncFrameAt(rank) == (rank == 0 ? 0_u64 : rank <= 9 ? 9_u64 : 18_u64))
        Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == 0x20435728)
        Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == 0xAA922F11)
        Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == 0xDE132EF2)
    }

    // An intra-only picture hidden in a superframe changes the coded size, as does the second key.
    // Each picture keeps its own, whichever order they are read in.
    const Large = [0x7AB55DD2_u32, 0x2072537B, 0xE6E0BA7A]
    const Small = [0x24D88361_u32, 0x3A68B0F8, 0xBB5388B4]
    const Tiny  = [0x953E02FB_u32, 0x973A4FBF, 0xB8179C7E]
    let shown = [
        {width: 96_s32, height: 64_s32, crc: Large}, {width: 32_s32, height: 24_s32, crc: Small},
        {width: 96_s32, height: 64_s32, crc: Large}, {width: 32_s32, height: 24_s32, crc: Small},
        {width: 8_s32, height: 8_s32, crc: Tiny}, {width: 8_s32, height: 8_s32, crc: Tiny}]
    var reader = expect Reader.open(videoFixturePath("vp9-intra-only.webm"), pictureOnly: true)
    var packed: Image
    for rank in [2_u64, 1, 0, 2, 3, 4, 5, 2]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(picture.isValid() and
                     picture.width == shown[rank].width and
                     picture.height == shown[rank].height)
        Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == shown[rank].crc[0])
        Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == shown[rank].crc[1])
        Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == shown[rank].crc[2])
        expect reader.decodeFrameInto(ref packed, rank)
        Swag.require(packed.width == picture.width and packed.height == picture.height)
    }

    Swag.require(reader.width() == 96 and reader.height() == 64)
    Swag.require(reader.frameCount() == 6)
    Swag.require(reader.syncFrameAt(1) == 4 and reader.syncFrameAt(5) == 6)
}
