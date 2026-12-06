#global if #command == Swag.CompilerCommand.Test
#global private

using Core

const Width  = 107_u32
const Height = 73_u32
const Count  = 9_u64

func referenceSample(bytes: [*] const u8, index: u64, bitDepth: u32)->u16
{
    if bitDepth == 8
    {
        return bytes[index]
    }

    return cast(u16, bytes[2 * index]) | (cast(u16, bytes[2 * index + 1]) << 8)
}

func verifyNative(picture: *Hevc.Frame, expected: [..] const u8, rank: u64, bitDepth: u32)
{
    Swag.require(rank < Count and picture.visibleWidth == Width and picture.visibleHeight == Height)
    Swag.require(picture.bitDepth == bitDepth)
    Swag.require(not picture.chromaWidth and not picture.chromaHeight)
    Swag.require(not picture.chromaB.count and not picture.chromaR.count)
    let first = rank * Width * Height
    for y in Height
    {
        let row = unwrap picture.lumaAt(cast(s32, picture.cropLeft), cast(s32, (picture.cropTop + y)))
        for x in Width
        {
            let sample = referenceSample(expected.buffer, first + y * Width + x, bitDepth)
            if row[x] != sample
            {
                Swag.print("HEVC monochrome frame ", rank, " (", x, ",", y, "): ", row[x], " != ", sample)
                Swag.require(false)
            }
        }
    }

    picture.outputNeeded = false
}

func checkNative(stem: string, expected: [..] const u8, bitDepth: u32)
{
    let bytes        = expect File.readAllBytes(videoFixturePath(Format.toString("%.hevc", stem).toString()))
    var source       = ByteSource.openMemory(bytes.toSlice())
    var scanner: AnnexBScanner
    var decoder: Hevc.Decoder
    var unit:    AnnexBNal
    var count, epoch = 0_u64
    expect scanner.open(ref source)
    while expect scanner.next(ref source, ref unit)
    {
        let started = expect decoder.readNalUnit(bytes.toSlice()[unit.payload until unit.payload + unit.size])
        if started and decoder.finishedFrame
        {
            let picture = decoder.finishedFrame
            if picture.isIrap
            {
                epoch = count
            }

            verifyNative(picture, expected, epoch + cast(u64, picture.poc), bitDepth)
            decoder.finishedFrame = null
            count += 1
        }
    }

    let picture = unwrap expect decoder.finishPicture()
    let rank    = picture.isIrap ? count : epoch + cast(u64, picture.poc)
    verifyNative(picture, expected, rank, bitDepth)
    Swag.require(count + 1 == Count)
}

func verifyPlanar(picture: *const PlanarFrame, expected: [..] const u8, rank: u64, bitDepth: u32, studio: bool)
{
    Swag.require(picture.width == Width and picture.height == Height and picture.isValid())
    Swag.require(picture.chromaShift == 1 and not picture.fullHeightChroma and picture.studioRange == studio)
    Swag.require(picture.strideChroma == (Width + 1) / 2 and picture.chromaHeight() == (Height + 1) / 2)
    let first    = rank * Width * Height
    let shift    = bitDepth - 8
    let rounding = (1_u16 << shift) >> 1
    for index in picture.luma.count
    {
        let sample  = referenceSample(expected.buffer, first + index, bitDepth)
        let reduced = Math.min(255_u16, (sample + rounding) >> shift)
        Swag.require(picture.luma[index] == cast(u8, reduced))
    }

    for index in picture.chromaB.count
    {
        Swag.require(picture.chromaB[index] == 128 and picture.chromaR[index] == 128)
    }
}

func checkFixture(stem: string, bitDepth: u32, studio: bool)
{
    let expected       = expect File.readAllBytes(videoFixturePath(Format.toString("%.gray", stem).toString()))
    let bytesPerSample = bitDepth == 8 ? 1_u64 : 2_u64
    Swag.require(expected.count == Count * Width * Height * bytesPerSample)
    checkNative(stem, expected.toSlice(), bitDepth)
    for extension in ["mp4", "mkv", "hevc"]
    {
        var reader = expect Reader.open(videoFixturePath(Format.toString("%.%",
                                                                         stem,
                                                                         extension).toString()))
        Swag.require(reader.hasPlanarFrames())
        var picture: PlanarFrame
        for rank in Count
        {
            expect reader.decodeFramePlanesInto(ref picture, rank)
            verifyPlanar(ref picture, expected.toSlice(), rank, bitDepth, studio)
        }

        Swag.require(reader.frameCount() == Count and reader.syncFrameAt(1) == 6)
        for rank in [1_u64, 6, 8, 0, 5]
        {
            expect reader.decodeFramePlanesInto(ref picture, rank)
            verifyPlanar(ref picture, expected.toSlice(), rank, bitDepth, studio)
        }
    }
}

#test
{
    checkFixture("ffmpeg-hevc-main400-8", 8, true)
}

#test
{
    checkFixture("ffmpeg-hevc-main400-10", 10, false)
}

#test
{
    checkFixture("ffmpeg-hevc-main400-12", 12, false)
}

#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc-main400-12.hevc"))
    var source = ByteSource.openMemory(bytes.toSlice())
    var scanner:  AnnexBScanner
    var unit:     AnnexBNal
    var sequence: [..] const u8 = bytes.toSlice()[until 0]
    expect scanner.open(ref source)
    while expect scanner.next(ref source, ref unit)
    {
        if ((bytes[unit.payload] >> 1) & 0x3F) == Hevc.NalSps
        {
            sequence = bytes.toSlice()[unit.payload until unit.payload + unit.size]
            break
        }
    }

    Swag.require(sequence.count != 0)
    var decoder: Hevc.Decoder
    decoder.monochromeStillOnly = true
    discard expect decoder.readNalUnit(sequence)
    let profile = decoder.sps[0]
    Swag.require(profile.valid and profile.chromaArrayType == 0 and profile.bitDepthLuma == 12)
}
