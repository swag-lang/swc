#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

#test
{
    const Fixture = "ffmpeg-hevc-main422-intra.hevc"
    let encoded = expect File.readAllBytes(videoFixturePath(Fixture))
    let bytes   = encoded.toSlice()

    var reader = expect Reader.openMemory(Fixture, bytes)
    var planes: PlanarFrame
    expect reader.decodeFramePlanesInto(ref planes, 0)
    Swag.require(planes.width == 128 and planes.height == 80)
    Swag.require(planes.chromaShift == 1 and planes.fullHeightChroma and planes.chromaHeight() == 80)

    var source = ByteSource.openMemory(bytes)
    var scanner: AnnexBScanner
    expect scanner.open(ref source)
    var decoder: Hevc.Decoder
    var unit:    AnnexBNal
    while expect scanner.next(ref source, ref unit)
    {
        discard expect decoder.readNalUnit(bytes[unit.payload until unit.payload + unit.size])
    }

    let picture = unwrap expect decoder.finishStillPicture()
    Swag.require(picture.visibleWidth == 128 and picture.visibleHeight == 80)
    Swag.require(picture.subWidthC == 2 and picture.subHeightC == 1 and picture.bitDepth == 10)

    // FFmpeg framemd5 of the packed Y, Cb and Cr planes in yuv422p10le.
    var digest: Hash.Md5
    for component in 3_u32
    {
        let rowBytes = cast(u64, component == 0 ? 128 : 64) * 2
        for row in 80_s32
        {
            let pixels = component == 0 ? unwrap picture.lumaAt(0, row) : picture.chromaAtMutable(component - 1, 0, row)
            digest.update(Swag.makeSlice(cast([*] const u8, pixels), rowBytes))
        }
    }

    Swag.require(Hash.Md5.toString(digest.finalize()) == "BFA28338F5CACDC7410FF40CC231DF39")
}

#test
{
    var frame: Hevc.Frame
    var sequence = Hevc.Sps{width: 128, height: 80, subWidthC: 2, subHeightC: 2, bitDepthLuma: 10}
    frame.prepare(ref sequence)
    let lumaSize   = frame.luma.count
    let chromaSize = frame.chromaB.count

    sequence.subHeightC = 1
    frame.prepare(ref sequence)
    let largerSize = frame.strideChroma * (80 + 2 * cast(u64, Hevc.FramePadding))
    Swag.require(frame.luma.count == lumaSize)
    Swag.require(frame.chromaB.count == largerSize and frame.chromaR.count == largerSize)

    sequence.subHeightC = 2
    frame.prepare(ref sequence)
    Swag.require(frame.luma.count == lumaSize)
    Swag.require(frame.chromaB.count == chromaSize and frame.chromaR.count == chromaSize)
}
