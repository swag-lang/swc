#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors, Pixel

// Packed Y, Cb, and Cr CRC-32 values from the VP8 decoder in FFmpeg 9.1.
const Reference: [8] [3] u32 = [
    [0xCF0D5364_u32, 0xF092C644, 0x1C3812E9], [0x0072BC24, 0x0D3913CE, 0x766FD16E],
    [0xEA3B3751, 0x5260997C, 0xD8A602A2], [0x2EEDB2B4, 0x8B9FB193, 0xAA234304],
    [0x4269AD89, 0xF849F6FD, 0xCE617872], [0x7F56E960, 0x75A05C07, 0xCE274451],
    [0xF9C227D8, 0xA93C1763, 0xF77E2C98], [0xEC23A9AC, 0x3E390A20, 0x1B7C7AA4]]

func checkPicture(reader: *Reader, picture: *PlanarFrame, rank: u64)
{
    Swag.require(picture.studioRange and picture.matrix == .Bt601)
    expect reader.decodeFramePlanesInto(picture, rank)
    Swag.require(picture.isValid() and picture.width == 79 and picture.height == 53)
    Swag.require(picture.strideLuma == 79 and picture.strideChroma == 40 and picture.chromaHeight() == 27)
    Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == Reference[rank][0])
    Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == Reference[rank][1])
    Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == Reference[rank][2])
    Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), cast(f64, rank) / 25, 0.000001))
}

// Use the file-backed index, seek across cluster cues and cross-check the packed output path.
#test
{
    let path = videoFixturePath("vp8-keyframes.webm")
    Swag.require(Reader.canOpen(path))
    var reader = expect Reader.open(path, pictureOnly: true)
    Swag.require(reader.streamInfo().codecName == "VP8" and reader.hasPlanarFrames())
    Swag.require(reader.width() == 79 and reader.height() == 53)
    Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))
    var picture: PlanarFrame
    for rank in [7_u64, 0, 5, 1, 6, 2, 4, 3]
    {
        checkPicture(&reader, &picture, rank)
    }

    Swag.require(reader.frameCount() == Reference.count)
    Swag.require(reader.frameAtTime(0.19) == 4)
    var expectedRgb: Image
    picture.view().convertToRgb(&expectedRgb)
    let rgb = expect reader.decodeFrame(3)
    Swag.require(Slice.equals(rgb.pixels.toSlice(), expectedRgb.pixels.toSlice()))
}

// Decode forward from memory, including the final partial chroma row.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("vp8-keyframes.webm"))
    var reader = expect Reader.openMemory("keyframes.webm", bytes.toSlice(), pictureOnly: true)
    Swag.require(reader.width() == 79 and reader.height() == 53 and reader.frameCount() == Reference.count)
    var picture: PlanarFrame
    for rank in Reference.count
    {
        checkPicture(&reader, &picture, rank)
    }
}

// The interleaved Opus track remains on its 48 kHz timeline across a picture seek.
#test
{
    var reader = expect Reader.open(videoFixturePath("vp8-keyframes.webm"))
    var tries  = 0
    while reader.audioTrackCount() == 0 and tries < 1000
    {
        Threading.Thread.sleep(1_ms)
        tries += 1
    }

    Swag.require(reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Opus and sound.sampleRateHz() == 48_000)
    Swag.require(sound.numChannels() == 1 and sound.sampleFrameCount() == 15_360)
    Swag.require(Math.isEqualEpsilon(sound.timelineStartSeconds(), 0.0, 0.000001))
    var picture: PlanarFrame
    checkPicture(&reader, &picture, 6)
    checkPicture(&reader, &picture, 0)
}

// Truncated and corrupted raw VP8 packets fail before a picture is published.
#test
{
    // FFprobe places the first packet after the four bytes of the SimpleBlock header.
    const Offset = 701_u64
    const Size   = 2811_u64
    let bytes = expect File.readAllBytes(videoFixturePath("vp8-keyframes.webm"))
    Swag.require(bytes.count >= Offset + Size)
    let body = bytes.toSlice()[Offset until Offset + Size]
    Swag.require(body[3] == 0x9D and body[4] == 0x01 and body[5] == 0x2A)
    var decoder: Pixel.Vp8.Decoder
    var outcome: Swag.Error

    discard catch decoder.decodeFrame(body, 80, 53) as outcome
    Swag.require(outcome.value() is InvalidFormatError)
    for count in [0_u64, 3, 9, 20, body.count - 32]
    {
        discard catch decoder.decodeFrame(body[until count], 79, 53) as outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }

    // The frame tag does not describe a displayed key picture after either change.
    var mutated: Array!{u8}
    mutated.add(body)
    for flag in [0x01_u8, 0x10]
    {
        mutated[0] = body[0] ^ flag
        discard catch decoder.decodeFrame(mutated.toSlice(), 79, 53) as outcome
        Swag.require(outcome.value() is UnsupportedFormatError)
    }

    let picture = expect decoder.decodeFrame(body, 79, 53)
    Swag.require(picture.isValidLayout() and picture.lumaStride == 80 and picture.chromaStride == 40)
}
