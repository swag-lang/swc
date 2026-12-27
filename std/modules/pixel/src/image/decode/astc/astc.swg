#global #[Swag.StrictSafety]

//! Format: ARM ASTC texture file decoder.
//! Supported: One two-dimensional texture, or slices stored as separate two-dimensional blocks, in every footprint
//!            of the LDR profile.
//! Not supported: Three-dimensional blocks. The file does not name its profile, so HDR blocks decode as errors.
//! Role: This file validates the header and exposes each slice as a Pixel image.
//
#global namespace Astc

using Core, Core.Errors

const HeaderSize = 16_u64

internal struct Decoder
{
    bytes:    maybe [..] const u8
    layout:   TextureFile.Layout
    surfaces: Array!{TextureFile.Surface}
}

private impl Decoder
{
    // Indexes the slices of the file.
    mtd index(buffer: [..] const u8, options: DecodeOptions) fail
    {
        func readSize(bytes: [..] const u8)->u32 => bytes[0] | (cast(u32, bytes[1]) << 8) | (cast(u32, bytes[2]) << 16)

        if buffer.count < HeaderSize or not matchesBuiltinSignature!{Decoder}(buffer)
        {
            fail InvalidFormatError{"ASTC header is truncated or invalid"}
        }

        let blockWidth  = buffer[4]
        let blockHeight = buffer[5]
        let width       = readSize(buffer[7 to])
        let height      = readSize(buffer[10 to])
        let depth       = readSize(buffer[13 to])
        if not width or not height or not depth
        {
            fail InvalidFormatError{"ASTC dimensions are invalid"}
        }

        if buffer[6] != 1
        {
            fail UnsupportedFormatError{"three-dimensional ASTC blocks are not supported"}
        }

        var known = false
        for footprint in Ktx2.AstcFootprints
        {
            known = known or (footprint.width == blockWidth and footprint.height == blockHeight)
        }

        if not known
        {
            fail InvalidFormatError{"ASTC block footprint is invalid"}
        }

        .layout.blocks    = blockWidth == 4 and blockHeight == 4 ? .ASTC4x4 : .ASTC
        .layout.footprint = {blockWidth, blockHeight}
        .layout.hasAlpha  = true
        .surfaces.clear()
        try options.checkImage(cast(s32, width), cast(s32, height), .layout.pixelFormat())
        try options.checkFrameCount(depth)
        var layoutCursor = TextureFile.Cursor{buffer, HeaderSize}
        for slice in depth
        {
            .surfaces.add(try layoutCursor.take(ref .layout, {width: cast(s32, width), height: cast(s32, height), depthSlice: slice}))
        }
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"ASTC - Adaptive Scalable Texture", ".astc"}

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
