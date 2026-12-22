#global private

using Core, Core.Errors, Pixel

// Packed Y, Cb, and Cr CRC-32 values from the VP8 decoder in FFmpeg 9.1.
const Reference: [8] [3] u32 = [
    [0xCF0D5364_u32, 0xF092C644, 0x1C3812E9], [0x0072BC24, 0x0D3913CE, 0x766FD16E],
    [0xEA3B3751, 0x5260997C, 0xD8A602A2], [0x2EEDB2B4, 0x8B9FB193, 0xAA234304],
    [0x4269AD89, 0xF849F6FD, 0xCE617872], [0x7F56E960, 0x75A05C07, 0xCE274451],
    [0xF9C227D8, 0xA93C1763, 0xF77E2C98], [0xEC23A9AC, 0x3E390A20, 0x1B7C7AA4]]

func checkPicture(reader: *Reader, picture: *PlanarFrame, rank: u64, crc: [3] u32, timestamp = -1.0)
{
    expect reader.decodeFramePlanesInto(picture, rank)
    Swag.require(picture.isValid() and picture.width == 79 and picture.height == 53)
    Swag.require(picture.strideLuma == 79 and picture.strideChroma == 40 and picture.chromaHeight() == 27)
    Swag.require(picture.studioRange and picture.matrix == .Bt601)
    Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == crc[0])
    Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == crc[1])
    Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == crc[2])
    let expectedTime = timestamp < 0 ? cast(f64, rank) / 25 : timestamp
    Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), expectedTime, 0.000001))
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
        checkPicture(ref reader, ref picture, rank, Reference[rank])
    }

    Swag.require(reader.frameCount() == Reference.count)
    Swag.require(reader.frameAtTime(0.19) == 4)
    var expectedRgb: Image
    picture.view().convertToRgb(ref expectedRgb)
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
        checkPicture(ref reader, ref picture, rank, Reference[rank])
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
    checkPicture(ref reader, ref picture, 6, Reference[6])
    checkPicture(ref reader, ref picture, 0, Reference[0])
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

    discard catch decoder.decodeFrame(body, 80, 53) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    for count in [0_u64, 3, 9, 20, body.count - 32]
    {
        discard catch decoder.decodeFrame(body[until count], 79, 53) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }

    // A reserved version and an undisplayed key picture fail as unsupported.
    var mutated: Array!{u8}
    mutated.add(body)
    for flag in [0x08_u8, 0x10]
    {
        mutated[0] = body[0] ^ flag
        discard catch decoder.decodeFrame(mutated.toSlice(), 79, 53) into outcome
        Swag.require(outcome.value() is UnsupportedFormatError)
    }

    let picture = expect decoder.decodeFrame(body, 79, 53)
    Swag.require(picture.isValidLayout() and picture.lumaStride == 80 and picture.chromaStride == 40)
    Swag.require(picture.studioRange and picture.matrix == .Bt601)
}

// The second fixture comprises two GOPs. Its P pictures use fractional and split motion.
const InterReference: [8] [3] u32 = [
    [0xCF0D5364_u32, 0xF092C644, 0x1C3812E9], [0x7F76A1F5, 0xC9FC7310, 0x146C204B],
    [0x6B293E0B, 0xD683DFE9, 0xE412F565], [0x7C55CE59, 0x4BF21C0C, 0x8DD3F1BE],
    [0xC9C3F2FC, 0x4663C4A1, 0x080147F2], [0xA1846C75, 0xCDB5F2B6, 0x94D27695],
    [0x5143FA0F, 0xD5007C03, 0xE3B96BA3], [0x1AF2A473, 0x7C683670, 0xC76E45FB]]

#test
{
    let path   = videoFixturePath("vp8-inter.webm")
    let bytes  = expect File.readAllBytes(path)
    var memory = expect Reader.openMemory("inter.webm", bytes.toSlice(), pictureOnly: true)
    var picture: PlanarFrame
    for rank in InterReference.count
    {
        checkPicture(ref memory, ref picture, rank, InterReference[rank])
    }

    var file = expect Reader.open(path, pictureOnly: true)
    for rank in [7_u64, 1, 5, 4, 3, 0, 6, 2, 2, 7]
    {
        checkPicture(ref file, ref picture, rank, InterReference[rank])
    }
}

// Decode failures invalidate the reference history until the next key picture.
#test
{
    let bytes = expect File.readAllBytes(videoFixturePath("vp8-inter.webm"))
    const KeyOffset   = 701_u64
    const KeyBytes    = 2811_u64
    const InterOffset = 3639_u64
    const InterBytes  = 991_u64
    Swag.require(bytes.count >= InterOffset + InterBytes)
    let key   = bytes.toSlice()[KeyOffset until KeyOffset + KeyBytes]
    let inter = bytes.toSlice()[InterOffset until InterOffset + InterBytes]
    Swag.require((key[0] & 1) == 0 and (inter[0] & 1) == 1)

    var decoder: Pixel.Vp8.Decoder
    var outcome: Swag.Error
    discard catch decoder.decodeFrame(inter, 79, 53) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    discard expect decoder.decodeFrame(key, 79, 53)
    discard expect decoder.decodeFrame(inter, 79, 53)
    discard catch decoder.decodeFrame(inter[until 8], 79, 53) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    discard catch decoder.decodeFrame(inter, 79, 53) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    let controlBytes = (cast(u64, inter[0]) >> 5) | (cast(u64, inter[1]) << 3) | (cast(u64, inter[2]) << 11)
    Swag.require(controlBytes == 136)

    // Keep the frame tag and control partition intact. The residual end can
    // follow a one-byte refill, a wide refill and short tail, or several
    // full refills before the coefficient reader runs out.
    for coefficientBytes in [1_u64, 8, 64]
    {
        discard expect decoder.decodeFrame(key, 79, 53)
        discard catch decoder.decodeFrame(inter[until 3 + controlBytes + coefficientBytes], 79, 53) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
        let details = cast(*const InvalidFormatError, unwrap outcome.value().buffer)
        Swag.require(details.message == "VP8 data ends inside a coefficient partition")
        discard catch decoder.decodeFrame(inter, 79, 53) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }

    discard expect decoder.decodeFrame(key, 79, 53)
    let view = expect decoder.decodeFrame(inter, 79, 53)
    Swag.require(view.isValidLayout() and view.studioRange and view.matrix == .Bt601)
}

// The reference-slot fixture refreshes and selects GOLDEN and ALT, keeps a segmentation
// map across P pictures, and disables probability refresh before another P picture.
// Its zero-motion and intra macroblocks also cover the remaining prediction paths.
#test
{
    const Crcs: [10] [3] u32 = [
        [0x556FA88D, 0xF1624578, 0xEC1C5D69], [0xD0850DCA, 0x47128D3F, 0x9F6AF2CB],
        [0x0E952BCD, 0x60286E02, 0xE4658189], [0xF5FCE38A, 0xB18A2160, 0x543BC7CC],
        [0xBC96FB0A, 0xDA6821D1, 0x5D8A376C], [0x1E8AFF50, 0xDB4F851E, 0xE6F3C86A],
        [0x4DAAF9D6, 0x34F00281, 0x988995E4], [0x07388215, 0xF627F170, 0xD328FAA2],
        [0xE79801FE, 0x37F5D501, 0xE9692B5D], [0xC4472509, 0x4B752F63, 0x79CD79ED]]

    var reader = expect Reader.open(videoFixturePath("vp8-references.webm"), pictureOnly: true)
    var picture: PlanarFrame
    for rank in [9_u64, 2, 1, 4, 7, 0, 3, 5, 6, 8, 8]
    {
        checkPicture(ref reader, ref picture, rank, Crcs[rank])
    }
}

// A P picture may switch from motion compensation to intra prediction within a row.
// The intra block takes its top-left samples from the row above the previous block.
#test
{
    const Crcs: [3] [3] u32 = [
        [0x9FFF19F9, 0x946E21CC, 0x6A63B31C],
        [0xC41F55D9, 0xC3D23461, 0x7B3D9233],
        [0x728FD819, 0xF4CEA15A, 0x9F6EF675]]
    const Timings: [3] f64 = [0.0, 0.033, 0.067]

    var reader = expect Reader.open(videoFixturePath("vp8-intra-neighbor.webm"), pictureOnly: true)
    Swag.require(reader.width() == 1280 and reader.height() == 720)
    var picture: PlanarFrame
    for rank in [2_u64, 0, 1]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(picture.isValid())
        Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == Crcs[rank][0])
        Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == Crcs[rank][1])
        Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == Crcs[rank][2])
        Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), Timings[rank], 0.000001))
    }
}

// Updating one loop-filter delta leaves all omitted reference and mode deltas in effect.
#test
{
    const Crcs: [3] [3] u32 = [
        [0xCF0D5364, 0xF092C644, 0x1C3812E9],
        [0xE6BB4CD3, 0x944BBD0F, 0x7AADF143],
        [0x6A275B5E, 0x2CBB8323, 0xA6DDB84F]]

    var reader = expect Reader.open(videoFixturePath("vp8-filter-deltas.webm"), pictureOnly: true)
    var picture: PlanarFrame
    for rank in [0_u64, 1, 2, 0, 2]
    {
        checkPicture(ref reader, ref picture, rank, Crcs[rank])
    }
}

// Check the bilinear interpolation profiles, including version 3's whole-sample chroma.
#test
{
    const Fixtures = ["vp8-version-1.webm", "vp8-version-2.webm", "vp8-version-3.webm"]
    const Crcs: [3] [10] [3] u32 = [
        [
            [0x4A6B76F1, 0x94DA72D0, 0xD37F61E2], [0x46D54CD5, 0x69F1C8AC, 0x49206802],
            [0xDDE863CE, 0x31B21640, 0xB6B8B287], [0xFB4930A7, 0x4A587666, 0xBC06A57F],
            [0x8E58EC59, 0x70EF49F0, 0x34E32C75], [0xF216236F, 0xDB4F851E, 0xE6F3C86A],
            [0xCAF6AF9D, 0x49D5E45B, 0x0E24565C], [0xBCB2EF81, 0x328A30FA, 0x24AE6002],
            [0x9D6B694F, 0x0740576F, 0x9DCEA8CB], [0x99E2590F, 0xDBA5B9F8, 0x78BFF051]],
        [
            [0x4A6B76F1, 0x94DA72D0, 0xD37F61E2], [0x73AAD2BE, 0x69F1C8AC, 0x49206802],
            [0xEF7634CD, 0xE6D226BA, 0x02C1277E], [0x4FF94A33, 0x1432029B, 0x1994002B],
            [0x850BDEFC, 0x6962D612, 0xACECEFBA], [0xF216236F, 0xDB4F851E, 0xE6F3C86A],
            [0xE595E798, 0x49D5E45B, 0x0E24565C], [0x9777FD46, 0x328A30FA, 0x24AE6002],
            [0x68A5343D, 0xAD238179, 0x0D9D2073], [0x0AB1B27F, 0x9FC506C8, 0x91DCB6D1]],
        [
            [0x4A6B76F1, 0x94DA72D0, 0xD37F61E2], [0xC0841316, 0x2702B574, 0xB4E80616],
            [0x475B538C, 0x0C48BBE8, 0x57CD195E], [0x0F7EA56B, 0xA225204D, 0x26E2255E],
            [0xFC517D4D, 0x3EE6BDF9, 0x2CDBD9B1], [0xF216236F, 0xDB4F851E, 0xE6F3C86A],
            [0x6B1DBE74, 0x50DF4AB3, 0x126A6399], [0x3AC0D4F9, 0x74401B7D, 0x2959E6B5],
            [0x9D5CE2D5, 0x00E6A93E, 0x15DBA7D8], [0xEB888992, 0x1658D564, 0x33871B54]]]

    var picture: PlanarFrame
    for fixture, index in Fixtures
    {
        var reader = expect Reader.open(videoFixturePath(fixture), pictureOnly: true)
        for rank in [9_u64, 2, 1, 4, 7, 0, 3, 5, 6, 8, 8]
        {
            checkPicture(ref reader, ref picture, rank, Crcs[index][rank])
        }
    }
}

private func checkLargeVp8Picture(reader: *Reader, picture: *PlanarFrame, rank: u64, crc: [3] u32)
{
    expect reader.decodeFramePlanesInto(picture, rank)
    Swag.require(picture.width == 640 and picture.height == 360)
    Swag.require(picture.strideLuma == 640 and picture.strideChroma == 320)
    Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == crc[0])
    Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == crc[1])
    Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == crc[2])
    Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), cast(f64, rank) / 25, 0.000001))
}

// A larger synthetic sequence checks inter prediction and hidden alternate-reference frames.
#test
{
    const Crcs: [12] [3] u32 = [
        [0x56C71C5E, 0x48800D2E, 0x9634338F], [0x332B814D, 0xDEC64DAA, 0x41148C52],
        [0x1529543A, 0xB3A2074A, 0x73CE3598], [0xF391D077, 0x8306EE7D, 0xB482308D],
        [0x4EB521CB, 0x4CB63793, 0x57418D9B], [0x3D1E252B, 0x55746F2A, 0xDD9242E0],
        [0xDC7925FC, 0x33AA3AC8, 0xB84AFAAF], [0x56BB4CF6, 0xDAA58D57, 0x1B4E0BFA],
        [0x40602D04, 0xD049CEBC, 0x4264733C], [0x014CA77C, 0x96193131, 0x66FD3762],
        [0x6FD36856, 0xA97D3A90, 0xB74687BF], [0x2683C153, 0xC38FED77, 0x4A646897]]

    let path   = videoFixturePath("ffmpeg-vp8-testsrc2-640x360.webm")
    let bytes  = expect File.readAllBytes(path)
    var reader = expect Reader.openMemory(path, bytes.toSlice(), pictureOnly: true)
    Swag.require(reader.streamInfo().codecName == "VP8")
    Swag.require(reader.width() == 640 and reader.height() == 360)
    Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))
    Swag.require(reader.frameCount() == Crcs.count)

    var picture: PlanarFrame
    for rank in Crcs.count
    {
        checkLargeVp8Picture(ref reader, ref picture, rank, Crcs[rank])
    }

    for rank in [11_u64, 0, 7, 1, 10, 4]
    {
        checkLargeVp8Picture(ref reader, ref picture, rank, Crcs[rank])
    }
}

// The two undisplayed ALTREF packets advance prediction and leave gaps in the display times.
#test
{
    const Crcs: [8] [3] u32 = [
        [0x556FA88D, 0xF1624578, 0xEC1C5D69], [0xD0850DCA, 0x47128D3F, 0x9F6AF2CB],
        [0xF5FCE38A, 0xB18A2160, 0x543BC7CC], [0xBC96FB0A, 0xDA6821D1, 0x5D8A376C],
        [0x1E8AFF50, 0xDB4F851E, 0xE6F3C86A], [0x4DAAF9D6, 0x34F00281, 0x988995E4],
        [0xE79801FE, 0x37F5D501, 0xE9692B5D], [0xC4472509, 0x4B752F63, 0x79CD79ED]]
    const Times = [0.0, 0.04, 0.12, 0.16, 0.20, 0.24, 0.32, 0.36]
    let path   = videoFixturePath("vp8-hidden.webm")
    let bytes  = expect File.readAllBytes(path)
    var memory = expect Reader.openMemory("hidden.webm", bytes.toSlice(), pictureOnly: true)
    Swag.require(memory.frameCount() == Crcs.count)
    Swag.require(Math.isEqualEpsilon(memory.durationInSeconds(), 0.4, 0.000001))
    Swag.require(memory.frameAtTime(0.35) == 6)
    var picture: PlanarFrame
    for rank in Crcs.count
    {
        checkPicture(ref memory, ref picture, rank, Crcs[rank], Times[rank])
    }

    var reader = expect Reader.open(path)
    for rank in [7_u64, 1, 6, 3, 0, 2, 5, 4, 7]
    {
        checkPicture(ref reader, ref picture, rank, Crcs[rank], Times[rank])
    }

    var tries = 0
    while reader.audioTrackCount() == 0 and tries < 1000
    {
        Threading.Thread.sleep(1_ms)
        tries += 1
    }

    Swag.require(reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Opus and sound.sampleRateHz() == 48_000)
    Swag.require(sound.numChannels() == 1 and sound.sampleFrameCount() == 19_200)
    Swag.require(Math.isEqualEpsilon(sound.timelineStartSeconds(), 0.0, 0.000001))
    Swag.require(reader.frameCount() == Crcs.count)
    Swag.require(reader.frameAtTime(0.10) == 1 and reader.frameAtTime(0.35) == 6)
}

// A cue at an undisplayed key starts at the first displayed picture it can decode.
#test
{
    const Crcs: [6] [3] u32 = [
        [0xD0850DCA, 0x47128D3F, 0x9F6AF2CB], [0xF5FCE38A, 0xB18A2160, 0x543BC7CC],
        [0xBC96FB0A, 0xDA6821D1, 0x5D8A376C], [0x4DAAF9D6, 0x34F00281, 0x988995E4],
        [0xE79801FE, 0x37F5D501, 0xE9692B5D], [0xC4472509, 0x4B752F63, 0x79CD79ED]]
    const Times = [0.0, 0.08, 0.12, 0.20, 0.28, 0.32]
    let path   = videoFixturePath("vp8-hidden-keys.webm")
    let bytes  = expect File.readAllBytes(path)
    var memory = expect Reader.openMemory("hidden-keys.webm", bytes.toSlice(), pictureOnly: true)
    Swag.require(memory.frameCount() == Crcs.count)
    Swag.require(memory.syncFrameAt(0) == 0 and memory.syncFrameAt(1) == 3)
    Swag.require(memory.frameAtTime(0.18) == 2 and memory.frameAtTime(0.21) == 3)
    var picture: PlanarFrame
    for rank in [5_u64, 0, 3, 1, 4, 2]
    {
        checkPicture(ref memory, ref picture, rank, Crcs[rank], Times[rank])
    }

    var reader         = expect Reader.open(path)
    let first          = expect reader.decodeKeyPicture(0.0)
    let firstDisplayed = expect reader.decodeFrame(0)
    Swag.require(Slice.equals(first.pixels.toSlice(), firstDisplayed.pixels.toSlice()))
    for rank in [5_u64, 0, 3, 1, 4, 2]
    {
        checkPicture(ref reader, ref picture, rank, Crcs[rank], Times[rank])
    }

    Swag.require(reader.frameCount() == Crcs.count)
    Swag.require(reader.syncFrameAt(0) == 0 and reader.syncFrameAt(1) == 3)
    let second = expect reader.decodeKeyPicture(0.18)
    let secondDisplayed = expect reader.decodeFrame(3)
    Swag.require(Slice.equals(second.pixels.toSlice(), secondDisplayed.pixels.toSlice()))
    checkPicture(ref reader, ref picture, 1, Crcs[1], Times[1])

    var previewer = expect Reader.open(path, pictureOnly: true)
    let fresh     = expect previewer.decodeKeyPicture(0.18)
    Swag.require(Slice.equals(fresh.pixels.toSlice(), secondDisplayed.pixels.toSlice()))
    checkPicture(ref previewer, ref picture, 0, Crcs[0], Times[0])

    var source = expect ByteSource.openFile(path.toString())
    var decoder:  Matroska.Decoder
    let pictures: IPictureOnlyDecoder = ref decoder
    let video:    IDecoder            = ref decoder
    let key:      IKeyPictureDecoder  = ref decoder
    let planes:   IPlanarDecoder      = ref decoder
    pictures.skipOtherTracks()
    discard expect video.open(ref source)
    Swag.require(expect key.seekKeyPicture(ref source, 0.18))
    Swag.require(decoder.keyWindow and decoder.presentationOrigin == 40_000_000)
    expect planes.decodeFramePlanes(ref source, ref picture)
    Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == Crcs[3][0])
    Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == Crcs[3][1])
    Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == Crcs[3][2])

    var tries = 0
    while reader.audioTrackCount() == 0 and tries < 1000
    {
        Threading.Thread.sleep(1_ms)
        tries += 1
    }

    Swag.require(reader.audioTrackCount() == 1)

    // The first displayed picture comes at 40 milliseconds, and sound is heard from there.
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Opus and sound.sampleRateHz() == 48_000)
    Swag.require(sound.numChannels() == 1 and sound.sampleFrameCount() == 19_200 - 1_920)
    Swag.require(Math.isEqualEpsilon(sound.timelineStartSeconds(), 0.0, 0.000001))
}

// Retrying a preview after the index completed with zero displayed pictures reports a format error.
#test
{
    let fixture = videoFixturePath("vp8-hidden-keys.webm")
    var reader  = expect Reader.open(fixture, pictureOnly: true)
    discard expect reader.decodeKeyPicture(0.18)
    reader.close()

    // These are the six displayed VP8 frame-tag positions in the fixture's SimpleBlocks.
    const DisplayTags = [3714_u64, 5442, 6518, 9975, 11443, 12392]
    var bytes = expect File.readAllBytes(fixture)
    for offset in DisplayTags
    {
        Swag.require((bytes[offset] & 0x11) == 0x11)
        bytes[offset] &= 0xEF
    }

    let path = videoTempPath("vp8-no-displayed-pictures", "webm")
    defer catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    reader = expect Reader.open(path, pictureOnly: true)
    for 2
    {
        var outcome: Swag.Error
        discard catch reader.decodeKeyPicture(0.18) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }
}
