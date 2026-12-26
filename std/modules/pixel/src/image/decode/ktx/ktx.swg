#global #[Swag.StrictSafety]

//! Format: Khronos Texture (KTX 1) decoder.
//! Supported: Mip levels, array layers, cube faces, and depth slices of OpenGL normalized, packed, half and full
//!            float pixels; BC1 through BC7, ETC1, ETC2, EAC, PVRTC, and two-dimensional ASTC blocks; either byte order.
//! Not supported: Integer and depth pixels, or files whose mip levels are left to the reader.
//! Role: This file maps the OpenGL formats and locates the images of each level.
//
#global namespace Ktx

using Core, Core.Errors

const Identifier: [12] u8 = [0xAB, 'K', 'T', 'X', ' ', '1', '1', 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]
const HeaderSize = 64_u64

// First OpenGL formats of the ASTC footprints.
private const AstcFirstLinear = 0x93B0_u32
private const AstcFirstSrgb   = 0x93D0_u32

internal struct Decoder
{
    bytes:    maybe [..] const u8
    layout:   TextureFile.Layout
    surfaces: Array!{TextureFile.Surface}
}

private func compressedLayout(internalFormat: u32, layout: *TextureFile.Layout)->bool
{
    if internalFormat >= AstcFirstLinear and internalFormat < AstcFirstSrgb + Ktx2.AstcFootprints.count
    {
        layout.isSrgb = internalFormat >= AstcFirstSrgb
        let index = internalFormat - (layout.isSrgb ? AstcFirstSrgb : AstcFirstLinear)
        if index >= Ktx2.AstcFootprints.count
        {
            return false
        }

        layout.blocks    = index ? .ASTC : .ASTC4x4
        layout.footprint = Ktx2.AstcFootprints[index]
        layout.hasAlpha  = true
        return true
    }

    switch internalFormat
    {
    case 0x83F0, 0x83F1, 0x8C4C, 0x8C4D:
        layout.blocks = .BC1

    case 0x83F2, 0x8C4E:
        layout.blocks = .BC2

    case 0x83F3, 0x8C4F:
        layout.blocks = .BC3

    case 0x8DBB:
        layout.blocks = .BC4

    case 0x8DBC:
        layout.blocks = .BC4Signed

    case 0x8DBD:
        layout.blocks = .BC5

    case 0x8DBE:
        layout.blocks = .BC5Signed

    case 0x8E8C, 0x8E8D:
        layout.blocks = .BC7

    case 0x8E8E:
        layout.blocks = .BC6HSigned

    case 0x8E8F:
        layout.blocks = .BC6HUnsigned

    case 0x8D64, 0x9274, 0x9275:
        layout.blocks = .ETC2RGB     // ETC1 blocks are valid ETC2 blocks.

    case 0x9270:
        layout.blocks = .EacR11

    case 0x9271:
        layout.blocks = .EacR11Signed

    case 0x9272:
        layout.blocks = .EacRg11

    case 0x9273:
        layout.blocks = .EacRg11Signed

    case 0x9276, 0x9277:
        layout.blocks = .ETC2PunchThrough

    case 0x9278, 0x9279:
        layout.blocks = .ETC2RGBA

    case 0x8C00, 0x8A55:
        layout.blocks = .PVRTC4RGB

    case 0x8C01, 0x8A54:
        layout.blocks = .PVRTC2RGB

    case 0x8C02, 0x8A57:
        layout.blocks = .PVRTC4RGBA

    case 0x8C03, 0x8A56:
        layout.blocks = .PVRTC2RGBA

    default:
        return false
    }

    switch internalFormat
    {
    case 0x8C4C, 0x8C4D, 0x8C4E, 0x8C4F, 0x8E8D, 0x9275,
         0x9277, 0x9279, 0x8A54, 0x8A55, 0x8A56, 0x8A57:
        layout.isSrgb = true
    }

    switch layout.blocks
    {
    case .BC1: layout.hasAlpha = internalFormat == 0x83F1 or internalFormat == 0x8C4D
    case .BC2, .BC3, .BC7, .ETC2RGBA: layout.hasAlpha = true
    default:   break
    }

    return true
}

// Channel orders of the OpenGL pixel formats.
private enum Channels
{
    R
    Rg
    Rgb
    Rgba
    Bgr
    Bgra
    Alpha
}

private func pixelLayout(glFormat, glType: u32, layout: *TextureFile.Layout)->bool
{
    var channels: Channels
    switch glFormat
    {
    case 0x1903, 0x1909:
        channels = .R     // RED, LUMINANCE

    case 0x8227, 0x190A:
        channels = .Rg     // RG, LUMINANCE_ALPHA

    case 0x1907:
        channels = .Rgb

    case 0x1908:
        channels = .Rgba

    case 0x80E0:
        channels = .Bgr

    case 0x80E1:
        channels = .Bgra

    case 0x1906:
        channels = .Alpha

    default:
        return false
    }

    const Words:       [4] PixelFormat         = [.Gray16, .GrayAlpha16, .RGB16, .RGBA16]
    const Halfs:       [4] PixelFormat         = [.GrayF16, .GrayAlphaF16, .RGBF16, .RGBAF16]
    const Reals:       [4] PixelFormat         = [.GrayF32, .GrayAlphaF32, .RGBF32, .RGBAF32]
    const Bytes:       [6] PixelFormat         = [.Gray8, .GrayAlpha8, .RGB8, .RGBA8, .BGR8, .BGRA8]
    const SignedBytes: [4] PackedTexels.Layout = [.Signed8, .Signed8x2, .Signed8x3, .Signed8x4]
    const SignedWords: [4] PackedTexels.Layout = [.Signed16, .Signed16x2, .Signed16x3, .Signed16x4]
    let order = cast(u32, channels)
    if channels <= .Rgba
    {
        switch glType
        {
        case 0x1400:
            layout.packed = SignedBytes[order]
            return true

        case 0x1402:
            layout.packed = SignedWords[order]
            return true

        case 0x1403:
            layout.format = Words[order]
            return true

        case 0x140B, 0x8D61:
            layout.format = Halfs[order]
            return true

        case 0x1406:
            layout.format = Reals[order]
            return true
        }
    }

    switch glType
    {
    case 0x1401 where channels == .Alpha:
        layout.packed = .Alpha8

    case 0x1401:
        layout.format = Bytes[order]

    case 0x8367 where channels == .Rgba:
        layout.format = .RGBA8     // UNSIGNED_INT_8_8_8_8_REV

    case 0x8367 where channels == .Bgra:
        layout.format = .BGRA8

    case 0x8363 where channels == .Rgb:
        layout.packed = .B5G6R5     // UNSIGNED_SHORT_5_6_5

    case 0x8364 where channels == .Rgb:
        layout.packed = .R5G6B5     // UNSIGNED_SHORT_5_6_5_REV

    case 0x8363 where channels == .Bgr:
        layout.packed = .R5G6B5

    case 0x8033 where channels == .Rgba:
        layout.packed = .R4G4B4A4     // UNSIGNED_SHORT_4_4_4_4

    case 0x8033 where channels == .Bgra:
        layout.packed = .B4G4R4A4High

    case 0x8365 where channels == .Bgra:
        layout.packed = .B4G4R4A4     // UNSIGNED_SHORT_4_4_4_4_REV

    case 0x8034 where channels == .Rgba:
        layout.packed = .R5G5B5A1     // UNSIGNED_SHORT_5_5_5_1

    case 0x8034 where channels == .Bgra:
        layout.packed = .B5G5R5A1High

    case 0x8366 where channels == .Bgra:
        layout.packed = .B5G5R5A1     // UNSIGNED_SHORT_1_5_5_5_REV

    case 0x8368 where channels == .Rgba:
        layout.packed = .R10G10B10A2     // UNSIGNED_INT_2_10_10_10_REV

    case 0x8368 where channels == .Bgra:
        layout.packed = .B10G10R10A2

    case 0x8C3B where channels == .Rgb:
        layout.packed = .R11G11B10Float

    case 0x8C3E where channels == .Rgb:
        layout.packed = .R9G9B9E5

    default:
        return false
    }

    return true
}

private struct Header
{
    bytes:   [..] const u8
    swapped: bool     // The file uses the other byte order.
}

private impl Header
{
    mtd const read(offset: u64)->u32
    {
        let value = Math.readLittleEndian!{u32}(.bytes, offset)
        return .swapped ? Swag.byteSwap(value) : value
    }
}

private impl Decoder
{
    // Validates the header and indexes every image.
    mtd index(buffer: [..] const u8, options: DecodeOptions) fail
    {
        if buffer.count < HeaderSize or not Slice.equals(buffer[until Identifier.count], Identifier)
        {
            fail InvalidFormatError{"KTX header is truncated or invalid"}
        }

        const NativeOrder  = 0x0403_0201_u32
        const SwappedOrder = 0x0102_0304_u32
        let order = Math.readLittleEndian!{u32}(buffer.buffer + 12)
        if order != NativeOrder and order != SwappedOrder
        {
            fail InvalidFormatError{"KTX byte order mark is invalid"}
        }

        let header         = Header{buffer, order == SwappedOrder}
        let glType         = header.read(16)
        let typeSize       = header.read(20)
        let glFormat       = header.read(24)
        let internalFormat = header.read(28)
        let width          = header.read(36)
        let height         = Math.max(header.read(40), 1_u32)
        let depth          = Math.max(header.read(44), 1_u32)
        let elements       = header.read(48)
        let faces          = header.read(52)
        let levels         = Math.max(header.read(56), 1_u32)
        let metadataSize   = header.read(60)
        if not width or width > Swag.S32.Max or height > Swag.S32.Max
        {
            fail UnsupportedFormatError{"KTX dimensions exceed the image limits"}
        }

        if (faces != 1 and faces != 6) or
           (faces == 6 and (width != height or depth != 1)) or
           levels > 32 or
           metadataSize % 4 or
           metadataSize > buffer.count - HeaderSize
        {
            fail InvalidFormatError{"KTX header fields disagree"}
        }

        .layout = {}
        .surfaces.clear()
        let known = glType ? pixelLayout(glFormat, glType, ref .layout) : compressedLayout(internalFormat, ref .layout)
        if not known
        {
            fail UnsupportedFormatError{"KTX pixel format is not supported"}
        }

        .layout.swappedUnit = header.swapped and glType ? typeSize : 0
        if .layout.swappedUnit > 4 or .layout.swappedUnit == 3
        {
            fail InvalidFormatError{"KTX sample size is invalid"}
        }

        try .readOrientation(header, metadataSize)

        // The rows of an uncompressed image and the size of a level are multiples of four bytes.
        const Alignment = 4
        let layers = Math.max(elements, 1_u32)
        try options.checkFrameCount(cast(u64, layers) * faces * levels)
        var cursor = TextureFile.Cursor{buffer, HeaderSize + metadataSize, Alignment}
        for level in levels
        {
            let levelWidth  = Math.max(width >> level, 1_u32)
            let levelHeight = Math.max(height >> level, 1_u32)
            let slices      = Math.max(depth >> level, 1_u32)
            try options.checkImage(cast(s32, levelWidth), cast(s32, levelHeight), .layout.pixelFormat())
            try options.checkFrameCount(.surfaces.count + cast(u64, layers) * faces * slices)
            if buffer.count - cursor.offset < 4
            {
                fail InvalidFormatError{"KTX level is truncated"}
            }

            // The size of a cube map that is not an array covers one face.
            let imageSize = header.read(cursor.offset)
            let first     = .surfaces.count
            cursor.offset += 4
            for layer in layers
            {
                for face in faces
                {
                    for slice in slices
                    {
                        .surfaces.add(try cursor.take(ref .layout, {width: cast(s32, levelWidth), height: cast(s32, levelHeight), level: level, layer: layer, face: face, depthSlice: slice}))
                    }

                    if faces == 6 and not elements
                    {
                        cursor.align()
                    }
                }
            }

            let images = faces == 6 and not elements ? 1_u64 : .surfaces.count - first
            if imageSize != images * .surfaces[first].length
            {
                fail InvalidFormatError{"KTX level size disagrees with its dimensions"}
            }

            cursor.align()
        }
    }

    // Finds the vertical direction of the rows, which run down when the file does not name it.
    mtd readOrientation(header: Header, size: u32) fail
    {
        let end    = HeaderSize + size
        var offset = HeaderSize
        while offset < end
        {
            let length = cast(u64, header.read(offset))
            offset += 4
            if length > end - offset
            {
                fail InvalidFormatError{"KTX key and value are truncated"}
            }

            let pair = header.bytes[offset until offset + length]
            const Key = "KTXorientation"
            if length > Key.count and cast(string, pair[until Key.count]) == Key and not pair[Key.count]
            {
                let value = cast(string, pair[Key.count + 1 to])
                if Utf8.indexOf(value, "T=u") != Swag.U64.Max
                {
                    .layout.topDown = false
                }
            }

            offset += (length + 3) & ~3_u64
        }
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"KTX - Khronos Texture", ".ktx"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
        where ends .surfaces
    {
        try .index(buffer, options)
        return try .layout.decode(buffer, .surfaces[0], options)
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where .bytes keeps buffer
        where ends .surfaces
    {
        try .index(buffer, options)
        .bytes = buffer
        return TextureFile.describe(.surfaces.toSlice())
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        return try .layout.decode(unwrap .bytes, .surfaces[index], options)
    }
}

impl IImageCompressedTextureDecoder for Decoder
{
    mtd impl readCompressed(target: *CompressedTextureSource, buffer: [..] const u8, index: u32, _: ImageFrameInfo, _: DecodeOptions)->bool fail
        where ends target.blocks
    {
        return try .layout.readCompressed(target, buffer, .surfaces[index])
    }
}
