#global namespace Gltf

using Core, Core.Math, Swag

private const Ktx2Identifier: [12] u8 = [0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]

// Keeps the authored RGBA8 tail. Level zero already lives in Scene.images.
func texelMipTail(bytes: [..] const u8, options: Pixel.DecodeOptions)->CompressedImage
{
    if bytes.count < Ktx2Identifier.count or Memory.compare(bytes.buffer, Ktx2Identifier.buffer, Ktx2Identifier.count) != 0
    {
        return {}
    }

    let mips = catch Pixel.Ktx2Levels.parse(bytes) { return {} }
    const Rgba8Unorm = 37
    const Rgba8Srgb  = 43
    if (mips.vkFormat != Rgba8Unorm and mips.vkFormat != Rgba8Srgb) or
       mips.levelCount < 2 or
       (Math.max(mips.width, mips.height) >> (mips.levelCount - 1)) == 0
    {
        return {}
    }

    var result = CompressedImage{format: .Rgba8, width: mips.width, height: mips.height, levels: mips.levelCount}
    for level in 1 until mips.levelCount
    {
        let range = mips.range(level)
        if range.offset > bytes.count or range.size > bytes.count - range.offset
        {
            return {}
        }

        let image  = catch mips.decodeLevel(bytes, level, bytes[range.offset until range.offset + range.size], options) { return {} }
        var pixels = image.convertedSamplesTo(.RGBA8)
        pixels.flip()
        result.blocks.add(pixels.pixels.toSlice())
    }

    return result
}

// Returns the GPU blocks of the KTX2 or DDS image `bytes`: every level, largest first, first row
// at the top. Universal KTX2 textures are transcoded to `compression`; textures stored as blocks
// keep theirs. The result has no levels when `compression` is `None`, or when the image is not one
// 2D texture of a block format the device contract knows.
func blockImage(bytes: [..] const u8, compression: TextureCompression, options: Pixel.DecodeOptions)->CompressedImage
{
    const DdsIdentifier: [4] u8 = [0x44, 0x44, 0x53, 0x20]
    var result: #returntype
    if compression == .None or bytes.count < 12
    {
        return result
    }

    var name = "image.ktx2"
    if Memory.compare(bytes.buffer, DdsIdentifier.buffer, 4) == 0
    {
        name = "image.dds"
    }
    else if Memory.compare(bytes.buffer, Ktx2Identifier.buffer, 12) != 0
    {
        return result
    }

    var readOptions = options
    readOptions.transcodeTarget = transcodeTargetOf(compression)

    let reader = catch Pixel.ImageReader.decode(name, bytes, readOptions) { return {} }
    var blocks: Array!{u8}
    var format = TextureFormat.Bc7
    for frame, level in reader.info.frames
    {
        // Only the levels of one 2D image, each half the size of the one before.
        let width  = Math.max(cast(u32, reader.info.frames[0].width) >> cast(u32, level), 1)
        let height = Math.max(cast(u32, reader.info.frames[0].height) >> cast(u32, level), 1)
        if frame.level != level or
           frame.layer or
           frame.face or
           frame.depthSlice or
           cast(u32, frame.width) != width or
           cast(u32, frame.height) != height
        {
            return {}
        }

        var source      = catch reader.readCompressedTexture(cast(u32, level)) { return {} }
        let levelFormat = blockFormatOf(source.format)

        if not source.turnTopDown() or (level and levelFormat != format)
        {
            return {}
        }

        format = levelFormat
        blocks.add(source.data())
    }

    if not blocks.count
    {
        return {}
    }

    result.format = format
    result.width  = cast(u32, reader.info.frames[0].width)
    result.height = cast(u32, reader.info.frames[0].height)
    result.levels = cast(u32, reader.info.frames.count)
    result.blocks = #move blocks
    return result
}
