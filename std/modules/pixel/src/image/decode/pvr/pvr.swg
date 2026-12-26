#global #[Swag.StrictSafety]

//! Format: PowerVR texture container decoder.
//! Supported: Version 2 and 3 files with mip levels, array layers, cube faces, and depth slices; normalized 8- and
//!            16-bit, packed, half and full float pixels; PVRTC, ETC1, ETC2, EAC, BC1 through BC7, and
//!            two-dimensional ASTC blocks.
//! Not supported: PVRTC-II, packed chroma, one-bit pixels, integer pixels, or big-endian files.
//! Role: This file maps the PowerVR pixel types and locates each image.
//
#global namespace Pvr

using Core, Core.Errors

const HeaderSize  = 52_u64
const Magic3      = 0x0352_5650_u32     // "PVR", 3
const Magic2      = 0x2152_5650_u32     // "PVR!"
const Magic2Place = 44_u64

// First numbers of the two-dimensional ASTC formats, in the order of their footprints.
private const AstcFirst = 27_u64

internal struct Decoder
{
    bytes:    maybe [..] const u8
    layout:   TextureFile.Layout
    surfaces: Array!{TextureFile.Surface}
}

private struct Extent
{
    width, height, depth:  u32
    levels, layers, faces: u32
}

// Maps a version 3 format that is a plain number.
private func numberedLayout(format: u64, layout: *TextureFile.Layout)->bool
{
    if format >= AstcFirst and format - AstcFirst < Ktx2.AstcFootprints.count
    {
        layout.blocks    = format == AstcFirst ? .ASTC4x4 : .ASTC
        layout.footprint = Ktx2.AstcFootprints[format - AstcFirst]
        layout.hasAlpha  = true
        return true
    }

    switch format
    {
    case 0:      layout.blocks = .PVRTC2RGB
    case 1:      layout.blocks = .PVRTC2RGBA
    case 2:      layout.blocks = .PVRTC4RGB
    case 3:      layout.blocks = .PVRTC4RGBA
    case 6, 22:  layout.blocks = .ETC2RGB
    case 7:      layout.blocks = .BC1
    case 8, 9:   layout.blocks = .BC2
    case 10, 11: layout.blocks = .BC3
    case 12:     layout.blocks = .BC4
    case 13:     layout.blocks = .BC5
    case 14:     layout.blocks = .BC6HUnsigned
    case 15:     layout.blocks = .BC7
    case 19:     layout.packed = .R9G9B9E5
    case 23:     layout.blocks = .ETC2RGBA
    case 24:     layout.blocks = .ETC2PunchThrough
    case 25:     layout.blocks = .EacR11
    case 26:     layout.blocks = .EacRg11
    default:     return false
    }

    layout.hasAlpha = layout.blocks == .BC1 or
                      layout.blocks == .BC2 or
                      layout.blocks == .BC3 or
                      layout.blocks == .BC7 or
                      layout.blocks == .ETC2RGBA
    if format == 8 or format == 10
    {
        layout.alphaMode = .Premultiplied     // DXT2, DXT4
    }

    return true
}

// Maps a version 3 format that lists its channels and their widths, from the highest bits.
private func channelLayout(channels: [..] const u8, widths: [..] const u8, channelType: u32, layout: *TextureFile.Layout)->bool
{
    var count = 0_u64
    while count < 4 and channels[count]
    {
        count += 1
    }

    var uniform = count != 0
    for i in 1 until count
    {
        uniform = uniform and widths[i] == widths[0]
    }

    const UnsignedByte  = 0_u32
    const SignedByte    = 1_u32
    const UnsignedShort = 4_u32
    const SignedShort   = 5_u32
    const UnsignedInt   = 8_u32
    const Float         = 12_u32
    const UnsignedFloat = 13_u32
    let names = cast(string, channels[until count])
    if uniform and widths[0] >= 8
    {
        const Words:       [4] PixelFormat         = [.Gray16, .GrayAlpha16, .RGB16, .RGBA16]
        const Halfs:       [4] PixelFormat         = [.GrayF16, .GrayAlphaF16, .RGBF16, .RGBAF16]
        const Reals:       [4] PixelFormat         = [.GrayF32, .GrayAlphaF32, .RGBF32, .RGBAF32]
        const SignedBytes: [4] PackedTexels.Layout = [.Signed8, .Signed8x2, .Signed8x3, .Signed8x4]
        const SignedWords: [4] PackedTexels.Layout = [.Signed16, .Signed16x2, .Signed16x3, .Signed16x4]
        let bits = widths[0]
        if channelType == UnsignedByte and bits == 8
        {
            switch names
            {
            case "r", "l", "i": layout.format = .Gray8
            case "rg", "la":    layout.format = .GrayAlpha8
            case "rgb":         layout.format = .RGB8
            case "bgr":         layout.format = .BGR8
            case "rgba":        layout.format = .RGBA8
            case "bgra":        layout.format = .BGRA8
            case "a":           layout.packed = .Alpha8
            default:            return false
            }

            return true
        }

        let ordered = names == "r" or
                      names == "rg" or
                      names == "rgb" or
                      names == "rgba" or
                      names == "l" or
                      names == "la"
        if not ordered
        {
            return false
        }

        switch channelType
        {
        case UnsignedShort where bits == 16: layout.format = Words[count - 1]
        case Float where bits == 16:         layout.format = Halfs[count - 1]
        case Float where bits == 32:         layout.format = Reals[count - 1]
        case SignedByte where bits == 8:     layout.packed = SignedBytes[count - 1]
        case SignedShort where bits == 16:   layout.packed = SignedWords[count - 1]
        default: return false
        }

        return true
    }

    // A packed color is one word, named from its highest bits.
    struct PackedName
    {
        names:  string
        widths: [4] u8
        kind:   u32
        layout: PackedTexels.Layout
    }

    const PackedNames: [10] PackedName = [
        {"rgb",  [5, 6, 5, 0],    UnsignedShort, .B5G6R5},
        {"bgr",  [5, 6, 5, 0],    UnsignedShort, .R5G6B5},
        {"rgba", [4, 4, 4, 4],    UnsignedShort, .R4G4B4A4},
        {"argb", [4, 4, 4, 4],    UnsignedShort, .B4G4R4A4},
        {"bgra", [4, 4, 4, 4],    UnsignedShort, .B4G4R4A4High},
        {"rgba", [5, 5, 5, 1],    UnsignedShort, .R5G5B5A1},
        {"argb", [1, 5, 5, 5],    UnsignedShort, .B5G5R5A1},
        {"abgr", [2, 10, 10, 10], UnsignedInt,   .R10G10B10A2},
        {"argb", [2, 10, 10, 10], UnsignedInt,   .B10G10R10A2},
        {"bgr",  [10, 11, 11, 0], UnsignedFloat, .R11G11B10Float}]
    for ref entry in PackedNames where entry.kind == channelType and entry.names == names and Slice.equals(entry.widths, widths)
    {
        layout.packed = entry.layout
        return true
    }

    return false
}

// Maps the pixel type of a version 2 file.
private func legacyLayout(pixelType: u32, hasAlpha: bool, layout: *TextureFile.Layout)->bool
{
    switch pixelType
    {
    case 0x10:       layout.packed = .R4G4B4A4
    case 0x11:       layout.packed = .R5G5B5A1
    case 0x12:       layout.format = .RGBA8
    case 0x13:       layout.packed = .B5G6R5
    case 0x15:       layout.format = .RGB8
    case 0x16:       layout.format = .Gray8
    case 0x17:       layout.format = .GrayAlpha8
    case 0x0C, 0x18: layout.blocks = hasAlpha ? .PVRTC2RGBA : .PVRTC2RGB
    case 0x0D, 0x19: layout.blocks = hasAlpha ? .PVRTC4RGBA : .PVRTC4RGB
    case 0x1A:       layout.format = .BGRA8
    case 0x1B:       layout.packed = .Alpha8
    case 0x20:       return numberedLayout(7, layout)
    case 0x21:       return numberedLayout(8, layout)
    case 0x22:       return numberedLayout(9, layout)
    case 0x23:       return numberedLayout(10, layout)
    case 0x24:       return numberedLayout(11, layout)
    case 0x36:       layout.blocks = .ETC2RGB
    default:         return false
    }

    return true
}

private impl Decoder
{
    // Validates the header and indexes every image.
    mtd index(buffer: [..] const u8, options: DecodeOptions) fail
    {
        if buffer.count < HeaderSize
        {
            fail InvalidFormatError{"PVR header is truncated"}
        }

        .layout = {}
        .surfaces.clear()
        if Math.readLittleEndian!{u32}(buffer.buffer) == Magic3
        {
            try .indexVersion3(buffer, options)
            return
        }

        if Math.readLittleEndian!{u32}(buffer.buffer + Magic2Place) != Magic2 or Math.readLittleEndian!{u32}(buffer.buffer) != HeaderSize
        {
            fail InvalidFormatError{"PVR signature is invalid"}
        }

        try .indexVersion2(buffer, options)
    }

    mtd indexVersion3(buffer: [..] const u8, options: DecodeOptions) fail
    {
        const Premultiplied = 2_u32
        let fields = cast([*] const u8, buffer.buffer)
        let format = Math.readLittleEndian!{u64}(fields + 8)
        let known  = format >> 32 ?
                     channelLayout(buffer[8 until 12], buffer[12 until 16], Math.readLittleEndian!{u32}(fields + 20), ref .layout) :
                     numberedLayout(format, ref .layout)
        if not known
        {
            fail UnsupportedFormatError{"PVR pixel format is not supported"}
        }

        if Math.readLittleEndian!{u32}(fields + 4) & Premultiplied
        {
            .layout.alphaMode = .Premultiplied
        }

        .layout.isSrgb = Math.readLittleEndian!{u32}(fields + 16) == 1
        let extent = Extent{
            height: Math.readLittleEndian!{u32}(fields + 24),
            width: Math.readLittleEndian!{u32}(fields + 28),
            depth: Math.readLittleEndian!{u32}(fields + 32),
            layers: Math.readLittleEndian!{u32}(fields + 36),
            faces: Math.readLittleEndian!{u32}(fields + 40),
            levels: Math.readLittleEndian!{u32}(fields + 44)}
        let metadataSize = Math.readLittleEndian!{u32}(fields + 48)
        if metadataSize > buffer.count - HeaderSize
        {
            fail InvalidFormatError{"PVR metadata is truncated"}
        }

        try .checkExtent(extent, options)
        try .readOrientation(buffer[HeaderSize until HeaderSize + metadataSize])
        var cursor = TextureFile.Cursor{buffer, HeaderSize + metadataSize}
        for level in extent.levels
        {
            for layer in extent.layers
            {
                for face in extent.faces
                {
                    try .addSlices(ref cursor, extent, level, layer, face, options)
                }
            }
        }
    }

    // The faces of a version 2 file follow each other with all their levels.
    mtd indexVersion2(buffer: [..] const u8, options: DecodeOptions) fail
    {
        const CubeMap = 0x1000_u32
        const Volume  = 0x4000_u32
        const Alpha   = 0x8000_u32
        const Flipped = 0x1_0000_u32
        let fields = cast([*] const u8, buffer.buffer)
        let flags  = Math.readLittleEndian!{u32}(fields + 16)
        if flags & Volume
        {
            fail UnsupportedFormatError{"PVR version 2 volume textures are not supported"}
        }

        let hasAlpha = (flags & Alpha) != 0 or Math.readLittleEndian!{u32}(fields + 40) != 0
        if not legacyLayout(flags & 0xFF, hasAlpha, ref .layout)
        {
            fail UnsupportedFormatError{"PVR pixel format is not supported"}
        }

        // Cube maps count their faces as surfaces, and the count of older files can be zero.
        let surfaces = Math.max(Math.readLittleEndian!{u32}(fields + 48), 1_u32)
        let faces    = flags & CubeMap ? 6_u32 : 1
        let extent   = Extent{
            height: Math.readLittleEndian!{u32}(fields + 4),
            width: Math.readLittleEndian!{u32}(fields + 8),
            depth: 1,
            levels: Math.min(Math.readLittleEndian!{u32}(fields + 12), 32_u32) + 1,
            layers: Math.max(surfaces / faces, 1_u32),
            faces: faces}
        try .checkExtent(extent, options)
        .layout.topDown = not (flags & Flipped)
        var cursor = TextureFile.Cursor{buffer, HeaderSize}
        for layer in extent.layers
        {
            for face in extent.faces
            {
                for level in extent.levels
                {
                    try .addSlices(ref cursor, extent, level, layer, face, options)
                }
            }
        }
    }

    mtd const checkExtent(extent: Extent, options: DecodeOptions) fail
    {
        let counted = extent.width and extent.height and extent.depth and extent.levels and extent.layers
        if not counted or (extent.faces != 1 and extent.faces != 6) or extent.levels > 32
        {
            fail InvalidFormatError{"PVR dimensions are invalid"}
        }

        if extent.width > Swag.S32.Max or extent.height > Swag.S32.Max
        {
            fail UnsupportedFormatError{"PVR dimensions exceed the image limits"}
        }

        try options.checkFrameCount(cast(u64, extent.levels) * extent.layers)
        try options.checkFrameCount(cast(u64, extent.levels) * extent.layers * extent.faces)
    }

    mtd addSlices(cursor: *TextureFile.Cursor, extent: Extent, level, layer, face: u32, options: DecodeOptions) fail
    {
        let width  = cast(s32, Math.max(extent.width >> level, 1_u32))
        let height = cast(s32, Math.max(extent.height >> level, 1_u32))
        let slices = Math.max(extent.depth >> level, 1_u32)
        try options.checkImage(width, height, .layout.pixelFormat())
        try options.checkFrameCount(.surfaces.count + slices)
        for slice in slices
        {
            .surfaces.add(try cursor.take(ref .layout, {width: width, height: height, level: level, layer: layer, face: face, depthSlice: slice}))
        }
    }

    // Reads the vertical direction of the rows, which run down unless the metadata reverses them.
    mtd readOrientation(metadata: [..] const u8) fail
    {
        const Orientation = 3_u32
        var rest = metadata
        while rest.count >= 12
        {
            let owner = Math.readLittleEndian!{u32}(rest, 0)
            let key   = Math.readLittleEndian!{u32}(rest, 4)
            let size  = Math.readLittleEndian!{u32}(rest, 8)
            if size > rest.count - 12
            {
                fail InvalidFormatError{"PVR metadata is truncated"}
            }

            if owner == Magic3 and key == Orientation and size >= 2
            {
                .layout.topDown = rest[13] == 0
            }

            rest = rest[12 + size to]
        }
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"PVR - PowerVR Texture", ".pvr"}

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
