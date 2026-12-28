#global private

using Core, Core.Errors

// Returns a fixture whose frames, which the format pads with zeros, are stored compressed.
func unpackedFixture(name: string)->Array!{u8}
{
    let packed = expect File.readAllBytes(videoFixturePath(Format.toString("%.mov.gz", name)))
    var gzip: Compress.Gzip
    return expect gzip.decompress(packed.toSlice())
}

// Every table of the format, frames of two fields, and each raster width.
#test
{
    struct Sample
    {
        name: string
        width, height: u32
    }

    const Samples = [
        Sample{"ffmpeg-dnxhd-1235", 1920, 1080},
        Sample{"ffmpeg-dnxhd-1241", 1920, 1080},
        Sample{"ffmpeg-dnxhd-1242", 1920, 1080},
        Sample{"ffmpeg-dnxhd-1250", 1280, 720},
        Sample{"ffmpeg-dnxhd-1252", 1280, 720},
        Sample{"ffmpeg-dnxhd-1258", 960, 720}]
    for sample in Samples
    {
        let bytes  = unpackedFixture(sample.name)
        var reader = expect Reader.openMemory("clip.mov", bytes.toSlice())
        let info   = reader.streamInfo()
        Swag.require(info.codecName == "Avid DNxHD")
        Swag.require(reader.displayWidth() == sample.width and reader.displayHeight() == sample.height)
        videoRequirePictures(ref reader, sample.name)
    }
}

// DNxHR of every size, depth and chroma format, and RGB.
#test
{
    for name in ["ffmpeg-dnxhr-lb-yuv422p", "ffmpeg-dnxhr-hqx-yuv422p10le", "ffmpeg-dnxhr-444-yuv444p10le", "ffmpeg-dnxhr-444-gbrp10le"]
    {
        var reader = expect Reader.open(videoFixturePath(Format.toString("%.mov", name)))
        let info   = reader.streamInfo()
        Swag.require(info.codecName == "Avid DNxHR" and info.width == 256 and info.height == 120)
        Swag.require(reader.syncFrameAt(1) == 1)
        videoRequirePictures(ref reader, name)
    }
}

// Damage anywhere in a frame is an error or another picture, and leaves the other frames alone.
#test
{
    const Name = "ffmpeg-dnxhr-lb-yuv422p"
    let bytes = expect File.readAllBytes(videoFixturePath(Format.toString("%.mov", Name)))
    var whole = expect Reader.openMemory("clip.mov", bytes.toSlice())
    var last: PlanarFrame
    expect whole.decodeFramePlanesInto(ref last, 1)

    // The first frame starts right after the header of the media box.
    let prefix = Utf8.indexOf(bytes.toSlice(), "mdat") + 4
    var random: Random.Generator!{Random.MersenneTwister64}
    random.seedU64(41)
    for turn in 200_u64
    {
        var damaged: Array!{u8}
        damaged.add(bytes.toSlice())
        for _ in 1 + turn % 4
        {
            // Half of the damage goes to the header and the row table.
            const HeaderSize = 640_u64
            const FrameSize  = 8192_u64
            let offset = random.nextU64() % (turn & 1 ? HeaderSize : FrameSize)
            damaged[prefix + offset] = cast(u8, random.nextU64() & 255)
        }

        var rejected: Swag.Error
        var reader = catch Reader.openMemory("clip.mov", damaged.toSlice()) into rejected orelse {}
        if not rejected.isEmpty()
        {
            continue
        }

        var picture: PlanarFrame
        catch reader.decodeFramePlanesInto(ref picture, 0)
        catch reader.decodeFramePlanesInto(ref picture, 1) into rejected
        if rejected.isEmpty() and reader.streamInfo().width == 256
        {
            Swag.require(Slice.equals(picture.luma.toSlice(), last.luma.toSlice()))
            Swag.require(Slice.equals(picture.chromaB.toSlice(), last.chromaB.toSlice()))
            Swag.require(Slice.equals(picture.chromaR.toSlice(), last.chromaR.toSlice()))
        }
    }
}
