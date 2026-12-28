#global #[Swag.StrictSafety]

//! Format: Pixel layouts and surfaces shared by the simple texture containers.
//! Supported: Uncompressed, packed and block-compressed surfaces stored at a known offset, in either row order
//!            and either byte order.
//! Role: This file turns one described surface of a texture file into an image or a compressed texture.
//
#global namespace TextureFile

using Core, Core.Errors

// How the texels of every surface of a file are stored.
internal struct Layout
{
    format:      PixelFormat = .RGBA8     // Uncompressed samples copied unchanged.
    packed:      PackedTexels.Layout
    blocks:      TextureBlocks.Format
    footprint:   TextureBlocks.Footprint
    swappedUnit: u32     // Bytes of each sample stored in the opposite byte order.
    isSrgb:      bool
    hasAlpha:    bool     // Compressed blocks carry alpha.
    topDown   = true
    alphaMode = AlphaMode.Straight
}

// One image of a texture file. `offset` and `length` stay inside the file.
internal struct Surface
{
    frame:  ImageFrameInfo
    offset: u64
    pitch:  u64
    length: u64
}

// Reads the surfaces of a file, one after the other.
internal struct Cursor
{
    bytes:     [..] const u8
    offset:    u64
    alignment: u32 = 1     // Rows of uncompressed images take a multiple of this size.
}

internal impl Cursor
{
    // Locates the next surface and moves behind it.
    mtd take(layout: *const Layout, frame: ImageFrameInfo)->Surface fail
    {
        let width  = cast(u32, frame.width)
        let height = cast(u32, frame.height)
        let pitch  = layout.rowPitch(width, .alignment)
        var result = Surface{frame, .offset, pitch, layout.surfaceBytes(width, height, pitch)}
        if .offset > .bytes.count or result.length > .bytes.count - .offset
        {
            fail InvalidFormatError{"texture image is truncated"}
        }

        result.frame.kind        = .Texture
        result.frame.pixelFormat = layout.pixelFormat()
        .offset += result.length
        return result
    }

    // Skips the padding in front of the next surface. The last one can omit it.
    mtd align()
    {
        .offset = Math.min((.offset + .alignment - 1) / .alignment * .alignment, .bytes.count)
    }
}

internal func describe(surfaces: [..] const Surface)->ImageSetInfo
{
    var result: #returntype
    for ref surface in surfaces
    {
        result.frames.add(surface.frame)
    }

    return result
}

internal impl Layout
{
    mtd const pixelFormat()->PixelFormat
    {
        if .blocks != .None
        {
            return TextureBlocks.decodedFormat(.blocks)
        }

        return .packed != .None ? PackedTexels.decodedFormat(.packed) : .format
    }

    // Floating-point texels hold linear light, unless they widen signed integers.
    mtd const colorEncoding()->ColorEncoding
    {
        if .blocks != .None
        {
            return TextureBlocks.colorEncoding(.blocks)
        }

        if .packed != .None
        {
            return PackedTexels.colorEncoding(.packed)
        }

        return .format.isFloat() ? .Linear : .Unspecified
    }

    mtd const texelBytes()->u64 => .packed != .None ? PackedTexels.texelBytes(.packed) : .format.bitsPerPixel() / 8

    // Returns the bytes of one row whose size is a multiple of `alignment`, or zero for blocks.
    mtd const rowPitch(width, alignment: u32)->u64
    {
        return .blocks != .None ? 0 : (cast(u64, width) * .texelBytes() + alignment - 1) / alignment * alignment
    }

    mtd const surfaceBytes(width, height: u32, pitch: u64)->u64
    {
        return .blocks != .None ? TextureBlocks.encodedBytes(.blocks, width, height, .footprint) : pitch * height
    }

    // Decodes a surface, or only its geometry.
    mtd const decode(bytes: [..] const u8, surface: Surface, options: DecodeOptions)->Image fail
        where waits
    {
        let format = .pixelFormat()
        try options.checkImage(surface.frame.width, surface.frame.height, format)
        if cast(u64, surface.frame.width) * (format.bitsPerPixel() / 8) > Swag.S32.Max
        {
            fail UnsupportedFormatError{"texture row exceeds the pixel limits"}
        }

        var result: #returntype
        result.init(surface.frame.width, surface.frame.height, format, format.hasAlpha() ? .alphaMode : .Straight)
        result.setColorEncoding(.colorEncoding())
        if not options.decodePixels
        {
            return result
        }

        if .blocks != .None and options.blockPlacement == .Gpu
        {
            discard try TextureBlocks.checkBlockDecodeGpu(ref result, surface.length, .blocks, .footprint)
        }

        result.allocPixels()
        var source = bytes[surface.offset until surface.offset + surface.length]
        var swapped: Array!{u8}
        if .swappedUnit > 1
        {
            swapped = swapUnits(source, .swappedUnit)
            source  = swapped.toSlice()
        }

        if .blocks != .None
        {
            discard try TextureBlocks.decode(ref result, source, .blocks, options.blockPlacement, .topDown, .footprint)
        }
        else if .packed != .None
        {
            PackedTexels.unpack(ref result, source, surface.pitch, .packed, .topDown)
        }
        else
        {
            let height = cast(u64, result.height)
            let stride = cast(u64, result.rowStride)
            for y in height
            {
                let row   = .topDown ? height - 1 - y : y
                let start = y * surface.pitch
                Slice.copy(result.pixels.toSlice()[row * stride until (row + 1) * stride], source[start until start + stride])
            }
        }

        return result
    }

    // Extracts the blocks that a GPU format carries unchanged.
    mtd const readCompressed(target: *CompressedTextureSource, bytes: [..] const u8, surface: Surface)->bool fail
        where ends target.blocks
    {
        var format: CompressedTextureFormat
        if not compressedFormat(.blocks, ref format)
        {
            return false
        }

        try target.initialize(format, surface.frame, .isSrgb, .hasAlpha, .alphaMode, .topDown,
                              bytes[surface.offset until surface.offset + surface.length], colorEncoding: .colorEncoding())
        return true
    }
}

private func swapUnits(source: [..] const u8, unit: u32)->Array!{u8}
{
    var result: #returntype
    result.resize(source.count)
    let target = result.toSlice()
    for at in source.count / unit
    {
        for byte in unit
        {
            target[at * unit + byte] = source[at * unit + unit - 1 - byte]
        }
    }

    return result
}

// Finds the GPU format that carries `blocks` unchanged.
internal func compressedFormat(blocks: TextureBlocks.Format, format: *CompressedTextureFormat)->bool
{
    switch blocks
    {
    case .BC1:          deref format = .BC1
    case .BC2:          deref format = .BC2
    case .BC3:          deref format = .BC3
    case .BC4:          deref format = .BC4
    case .BC5:          deref format = .BC5
    case .BC6HUnsigned: deref format = .BC6HUnsigned
    case .BC6HSigned:   deref format = .BC6HSigned
    case .BC7:          deref format = .BC7
    case .ETC2RGB:      deref format = .ETC2RGB
    case .ETC2RGBA:     deref format = .ETC2RGBA
    case .ASTC4x4:      deref format = .ASTC4x4
    default:            return false
    }

    return true
}
