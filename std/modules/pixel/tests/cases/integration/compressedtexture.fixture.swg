#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func addCompressedDdsU32(result: *ConcatBuffer, value: u32)
{
    result.addNative(cast(u8, value & 0xFF))
    result.addNative(cast(u8, (value >> 8) & 0xFF))
    result.addNative(cast(u8, (value >> 16) & 0xFF))
    result.addNative(cast(u8, value >> 24))
}

internal func compressedDdsFixture(format: CompressedTextureFormat)->ConcatBuffer
{
    let blockBytes = format == .BC1 or format == .BC4 ? 8_u32 : 16_u32
    var result: ConcatBuffer
    addCompressedDdsU32(ref result, 0x20534444)     // DDS signature.
    addCompressedDdsU32(ref result, 124)            // Header size.
    addCompressedDdsU32(ref result, 0x00081007)     // Required flags and linear-size flag.
    addCompressedDdsU32(ref result, 4)              // Height.
    addCompressedDdsU32(ref result, 4)              // Width.
    addCompressedDdsU32(ref result, blockBytes)
    addCompressedDdsU32(ref result, 0)
    addCompressedDdsU32(ref result, 0)
    for _ in 11
    {
        addCompressedDdsU32(ref result, 0)
    }

    addCompressedDdsU32(ref result, 32)     // Pixel-format size.
    addCompressedDdsU32(ref result, format == .BC1 ? 5 : 4)     // FourCC and BC1 alpha pixels.
    switch #complete format
    {
    case .BC1:
        addCompressedDdsU32(ref result, 0x31545844)     // DXT1.

    case .BC2:
        addCompressedDdsU32(ref result, 0x33545844)     // DXT3.

    case .BC3:
        addCompressedDdsU32(ref result, 0x35545844)     // DXT5.

    case .BC4:
        addCompressedDdsU32(ref result, 0x31495441)     // ATI1.

    case .BC5:
        addCompressedDdsU32(ref result, 0x32495441)     // ATI2.

    case .BC6HUnsigned, .BC6HSigned, .BC7:
        unreachable     // BC6H and BC7 need a dedicated DX10 block fixture.

    case .ASTC4x4, .ETC2RGB, .ETC2RGBA:
        unreachable     // DDS has no ASTC or ETC2 block format.
    }

    for _ in 5
    {
        addCompressedDdsU32(ref result, 0)
    }

    addCompressedDdsU32(ref result, 0x1000)     // Texture caps.
    for _ in 4
    {
        addCompressedDdsU32(ref result, 0)
    }

    if format == .BC4
    {
        // A BC4 red-channel gradient must use the decoded-image upload fallback.
        result.addBytes([255_u8, 0, 0x88, 0xC6, 0xFA, 0, 0, 0])
    }
    else if format == .BC5
    {
        // Distinct red and green gradients check both unsigned channels through the fallback.
        result.addBytes([255_u8, 0, 0x88, 0xC6, 0xFA, 0, 0, 0,
                         0_u8, 255, 0x88, 0xC6, 0xFA, 0, 0, 0])
    }
    else
    {
        if format == .BC2
        {
            result.addBytes([0x00_u8, 0x00, 0x55, 0x55, 0xAA, 0xAA, 0xFF, 0xFF])
        }
        else if format == .BC3
        {
            result.addBytes([255_u8, 0])     // Alpha endpoints.
            var alphaIndices = 0_u64
            for y in 4
            {
                for x in 4
                {
                    alphaIndices |= cast(u64, y) << (cast(u64, (y * 4 + x) * 3))
                }
            }

            for byte in 6
            {
                result.addNative(cast(u8, (alphaIndices >> (byte * 8)) & 0xFF))
            }
        }

        // Red and green endpoints with distinct color-index rows make orientation errors visible.
        result.addBytes([0x00_u8, 0xF8, 0xE0, 0x07, 0x00, 0x55, 0xAA, 0xFF])
    }

    return result
}

internal func renderCompressedTexture(renderer: IRenderer, texture: Texture)->Image fail
{
    var target = renderer.createRenderTarget(4, 4)
    if not target.colorBuffer.isValid()
    {
        fail RenderResourceError{"could not allocate the compressed-texture test target"}
    }

    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.setInterpolationMode(.Pixel)
    painter.clear(Argb.Zero)
    painter.drawTexture({0, 0, 4, 4}, {0, 0, 4, 4}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    return renderer.readRenderTarget(ref target, 0, 0, 4, 4)
}
