//! Format: Khronos Texture 2 encoder.
//! Supported: One uncompressed 2D level in every packed PixelFormat integer or float layout.
//! Not supported: Supercompression, block compression, mipmap generation, arrays, or cubemaps.
//! Role: This file writes a Vulkan-format KTX2 texture and its matching basic DFD.
//
#global #[Swag.StrictSafety]
#global namespace Ktx2

using Core, Core.Errors

internal struct Encoder {}

// The header, one level, the format of four channels, and the alignment of at most 16 bytes.
private const MaxHeaderWords = (HeaderSize + 24 + 28 + 64 + 16) / 4

#[Swag.Inline]
private func writeU64(target: [..] u32, value: u64)
{
    target[0] = cast #wrap(u32, value)
    target[1] = cast(u32, (value >> 32))
}

func formatInfo(format: PixelFormat, vk: *u32, typeSize: *u32, channelIds: *[4] u8, floating: *bool)
{
    switch #complete format
    {
    case .Gray8:
        deref vk = 9

    case .GrayAlpha8:
        deref vk = 16
        (deref channelIds)[1] = 15

    case .Gray16:
        deref vk       = 70
        deref typeSize = 2

    case .GrayAlpha16:
        deref vk              = 77
        deref typeSize        = 2
        (deref channelIds)[1] = 15

    case .GrayF16:
        deref vk       = 76
        deref typeSize = 2
        deref floating = true

    case .GrayAlphaF16:
        deref vk              = 83
        deref typeSize        = 2
        deref floating        = true
        (deref channelIds)[1] = 15

    case .GrayF32:
        deref vk       = 100
        deref typeSize = 4
        deref floating = true

    case .GrayAlphaF32:
        deref vk              = 103
        deref typeSize        = 4
        deref floating        = true
        (deref channelIds)[1] = 15

    case .RGB8:
        deref vk = 23

    case .BGR8:
        deref vk         = 30
        deref channelIds = [2, 1, 0, 15]

    case .RGBA8:
        deref vk = 37
        (deref channelIds)[3] = 15

    case .BGRA8:
        deref vk         = 44
        deref channelIds = [2, 1, 0, 15]

    case .RGB16:
        deref vk       = 84
        deref typeSize = 2

    case .RGBA16:
        deref vk              = 91
        deref typeSize        = 2
        (deref channelIds)[3] = 15

    case .RGBF16:
        deref vk       = 90
        deref typeSize = 2
        deref floating = true

    case .RGBAF16:
        deref vk              = 97
        deref typeSize        = 2
        deref floating        = true
        (deref channelIds)[3] = 15

    case .RGBF32:
        deref vk       = 106
        deref typeSize = 4
        deref floating = true

    case .RGBAF32:
        deref vk              = 109
        deref typeSize        = 4
        deref floating        = true
        (deref channelIds)[3] = 15

    case .Yuv420, .Yuv422, .Yuv444:
        unreachable
    }
}

func writeDfd(target: [..] u32, image: Image, typeSize: u32, channelIds: *[4] u8, floating: bool)
{
    let channels  = cast(u32, image.pixelFormat.channels())
    let blockSize = 24_u32 + channels * 16
    target[0] = blockSize + 4
    target[2] = (blockSize << 16) | 2     // KDF version 2.
    // RGBSDA model, BT.709 primaries and linear transfer.
    target[3] = 0x0001_0101 | (image.alphaMode == .Premultiplied ? 0x0100_0000 : 0)
    target[5] = image.bytesPerPixel

    let bits       = typeSize * 8
    let floatLower = typeSize == 2 ? 0xBC00_u32 : 0xBF800000_u32
    let floatUpper = typeSize == 2 ? 0x3C00_u32 : 0x3F800000_u32
    let lower      = floating ? floatLower : 0
    let upper      = floating ? floatUpper : ((1_u32 << bits) - 1)
    for channel in channels
    {
        let sample      = target[7 + channel * 4 until 11 + channel * 4]
        let channelType = (deref channelIds)[channel] | (floating ? 0x80 : 0)
        sample[0] = (channel * bits) | ((bits - 1) << 16) | (cast(u32, channelType) << 24)
        sample[2] = lower
        sample[3] = upper
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"KTX2 - Khronos Texture", ".ktx2"}

    mtd impl encode(result: *ConcatBuffer, image: Image, _: maybe any) fail
        where ends result.firstBucket
    {
        if not image.isValid() or not image.pixelFormat.isPacked()
        {
            fail InvalidFormatError{"invalid packed image"}
        }

        var vk:         u32
        var typeSize = 1_u32
        var channelIds: [4] u8 = [0, 1, 2, 3]
        var floating:   bool
        formatInfo(image.pixelFormat, ref vk, ref typeSize, ref channelIds, ref floating)
        let dfdLength  = 28_u64 + cast(u64, image.pixelFormat.channels()) * 16
        let dfdOffset  = HeaderSize + 24
        let alignment  = cast(u64, try Math.lcm(4, image.bytesPerPixel))
        let dataOffset = (dfdOffset + dfdLength + alignment - 1) / alignment * alignment

        result.grow(dataOffset + image.byteCount)
        var header: [MaxHeaderWords] u32
        Slice.copy(Slice.asMutableBytes(header)[0 until Identifier.count], Identifier)
        header[3]  = vk
        header[4]  = typeSize
        header[5]  = cast(u32, image.width)
        header[6]  = cast(u32, image.height)
        header[9]  = 1     // One face.
        header[10] = 1     // One level.
        header[12] = cast(u32, dfdOffset)
        header[13] = cast(u32, dfdLength)

        let level = header[HeaderSize / 4 until HeaderSize / 4 + 6]
        writeU64(level, dataOffset)
        writeU64(level[2 to], image.byteCount)
        writeU64(level[4 to], image.byteCount)
        writeDfd(header[dfdOffset / 4 to], image, typeSize, ref channelIds, floating)

        #static if Core.BIG_ENDIAN
        {
            // The identifier is already stored as literal bytes.
            for index in 3 until dataOffset / 4
            {
                header[index] = Swag.byteSwap(header[index])
            }
        }

        result.addBytes(Slice.asBytes(header)[0 until dataOffset])
        let target = result.reserveInPlace(image.byteCount)
        let pixels = image.pixels.toSlice()
        let stride = cast(u64, image.rowStride)
        for y in image.height
        {
            let storageY = cast(u64, image.height - y - 1)
            Slice.copy(target[cast(u64, y) * stride until cast(u64, y + 1) * stride], pixels[storageY * stride until (storageY + 1) * stride])
        }
    }
}
