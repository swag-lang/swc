#global #[Swag.StrictSafety]
#global public

using Core, Core.Errors

// GPU block format preserved by a compressed texture source.
public enum CompressedTextureFormat
{
    BC1              // Four-by-four DXT1 blocks with optional one-bit alpha.
    BC2              // Four-by-four DXT3 blocks with explicit alpha.
    BC3              // Four-by-four DXT5 blocks with interpolated alpha.
    BC4              // Four-by-four unsigned single-channel blocks.
    BC5              // Four-by-four unsigned two-channel blocks.
    BC6HUnsigned     // Four-by-four 16-byte HDR RGB blocks of unsigned half floats.
    BC6HSigned       // Four-by-four 16-byte HDR RGB blocks of signed half floats.
    BC7              // Four-by-four mode-coded RGBA blocks.
    ASTC4x4          // Four-by-four 16-byte ASTC LDR blocks.
    ETC2RGB          // Four-by-four 8-byte ETC2 RGB blocks, which include ETC1 blocks.
    ETC2RGBA         // Four-by-four 16-byte blocks: an 8-byte EAC alpha block, then an 8-byte ETC2 RGB block.
}

internal impl CompressedTextureFormat
{
    mtd const canFlipRows(height: u32)->bool
    {
        switch #complete me
        {
        case .BC1, .BC2, .BC3, .BC4, .BC5: return height % 4 == 0
        case .BC6HUnsigned, .BC6HSigned, .BC7, .ASTC4x4, .ETC2RGB, .ETC2RGBA: return false
        }
    }
}

internal func transcodedBlockFormat(target: CompressedTextureTarget, hasAlpha: bool)->CompressedTextureFormat
{
    switch target
    {
    case .BC7:     return .BC7
    case .ASTC4x4: return .ASTC4x4
    case .ETC2:    return hasAlpha ? .ETC2RGBA : .ETC2RGB
    }
}

// Owns one validated compressed texture subresource extracted from a container.
//
// The block bytes remain valid for the lifetime of this value. Renderers borrow them only during
// upload; keep the source when a texture must be recreated after its renderer resets.
#[Swag.NoCopy]
public struct CompressedTextureSource
{
    public readonly
    {
        format:     CompressedTextureFormat = .BC3     // Block encoding used by the owned payload; BC4 and BC5 decode to grayscale and RG color, BC6H to RGB half floats, the other formats to RGBA.
        width:      s32           // Subresource width in texels.
        height:     s32           // Subresource height in texels.
        level:      u32           // Zero-based mip level in the source container.
        layer:      u32           // Zero-based array or document layer.
        face:       u32           // Cube face in +X, -X, +Y, -Y, +Z, -Z order.
        depthSlice: u32           // Zero-based depth slice at this mip level.
        isSrgb:     bool          // Whether the source container labels the blocks as sRGB.
        hasAlpha:   bool          // Whether the source format declares alpha samples; BC4/BC5 have color channels but no alpha.
        alphaMode:  AlphaMode     // Alpha association declared by the source container.
    }

    blocks: Array!{u8}
    internal sourceTopDown: bool
}

// Number of bytes in one four-by-four block of `format`.
private func compressedBlockSize(format: CompressedTextureFormat)->u64
{
    switch #complete format
    {
    case .BC1, .BC4, .ETC2RGB: return 8
    case .BC2, .BC3, .BC5, .BC6HUnsigned, .BC6HSigned, .BC7, .ASTC4x4, .ETC2RGBA: return 16
    }
}

// Number of bytes in a supported block-compressed image with positive texel dimensions.
internal func compressedBlockByteCount(format: CompressedTextureFormat, width, height: s32)->u64 fail
{
    if width <= 0 or height <= 0
    {
        fail InvalidFormatError{"compressed texture dimensions must be positive"}
    }

    let columns = (cast(u64, width) + 3) / 4
    let rows    = (cast(u64, height) + 3) / 4
    return columns * rows * compressedBlockSize(format)
}

private func flipBcColorRows(block: [..] u8)
{
    // Each byte after the two RGB565 endpoints holds one row of color indices.
    let first  = block[4]
    let second = block[5]
    block[4] = block[7]
    block[5] = block[6]
    block[6] = second
    block[7] = first
}

private func flipBcChannelRows(block: [..] u8)
{
    let bits    = Math.readLittleEndian!{u64}(block, 0)
    let indices = bits >> 16
    let flipped = ((indices & 0xFFF_u64) << 36) |
                  ((indices & (0xFFF_u64 << 12)) << 12) |
                  ((indices & (0xFFF_u64 << 24)) >> 12) |
                  ((indices & (0xFFF_u64 << 36)) >> 36)
    Math.writeLittleEndian(block, 0, (bits & 0xFFFF) | (flipped << 16))
}

// Maximum supported payload size for an image with these dimensions; BC2/BC3/BC5/BC7, ASTC, and ETC2 RGBA use 16 bytes per block.
internal func compressedTextureMaxByteCount(width, height: s32)->u64 fail
{
    return try compressedBlockByteCount(.BC3, width, height)
}

impl CompressedTextureSource
{
    // Returns a read-only view of the owned block payload in [[Pixel.CompressedTextureSource.format]].
    //
    // The view remains valid while this source stays alive and unchanged.
    mtd const data()->[..] const u8 => .blocks.toSlice()

    // Reports whether the first row of blocks holds the top of the image, as GPU APIs that place
    // texture coordinate zero at the top expect. Otherwise it holds the bottom, as [[Pixel.Image]]
    // rows do.
    mtd const isTopDown()->bool => .sourceTopDown

    // Puts the first row of blocks at the top of the image, as GPU APIs that place texture
    // coordinate zero at the top expect, and returns `true`; returns `false` and keeps the blocks
    // when they cannot be turned. BC1 to BC5 blocks turn when the height is a multiple of four;
    // BC6H, BC7, ASTC, and ETC2 blocks never turn, and keep the orientation of their container.
    // [[Pixel.CompressedTextureSource.decode]] reads either orientation.
    mtd turnTopDown()->bool
    {
        if .sourceTopDown
        {
            return true
        }

        if not .format.canFlipRows(cast(u32, .height))
        {
            return false
        }

        .flipRows()
        .sourceTopDown = true
        return true
    }

    // Reverses the order of the block rows and the texel rows inside each block.
    private mtd flipRows()
    {
        let columns   = (cast(u64, .width) + 3) / 4
        let rows      = cast(u64, .height) / 4
        let blockSize = compressedBlockSize(.format)
        let bytes     = .blocks.toSlice()
        for row in 0 until rows / 2
        {
            let opposite = rows - row - 1
            for column in columns
            {
                let first  = bytes[(row * columns + column) * blockSize to][until blockSize]
                let second = bytes[(opposite * columns + column) * blockSize to][until blockSize]
                for byte in blockSize
                {
                    swap(ref first[byte], ref second[byte])
                }
            }
        }

        for block in 0 until columns * rows
        {
            let address = bytes[block * blockSize to][until blockSize]
            if .format == .BC1
            {
                flipBcColorRows(address)
                continue
            }

            if .format == .BC2
            {
                // BC2 stores four 16-bit rows of explicit four-bit alpha before the
                // BC1-style color block. Reverse both row groups within the block.
                for byte in 0 until 2
                {
                    let first = address[byte]
                    address[byte]     = address[6 + byte]
                    address[6 + byte] = first
                    let second = address[2 + byte]
                    address[2 + byte] = address[4 + byte]
                    address[4 + byte] = second
                }

                flipBcColorRows(address[8 to])
                continue
            }

            if .format == .BC4
            {
                flipBcChannelRows(address)
                continue
            }

            if .format == .BC5
            {
                flipBcChannelRows(address)
                flipBcChannelRows(address[8 to])
                continue
            }

            flipBcChannelRows(address)
            flipBcColorRows(address[8 to])
        }
    }

    internal mtd const retainedCapacity()->u64 => .blocks.capacity

    internal mtd initialize(format: CompressedTextureFormat, frame: ImageFrameInfo, isSrgb, hasAlpha: bool, alphaMode: AlphaMode, sourceTopDown: bool, data: [..] const u8) fail
        where ends .blocks
    {
        let expected = try compressedBlockByteCount(format, frame.width, frame.height)
        if data.count != expected
        {
            fail InvalidFormatError{"compressed texture payload size disagrees with its dimensions"}
        }

        .width      = frame.width
        .height     = frame.height
        .format     = format
        .level      = frame.level
        .layer      = frame.layer
        .face       = frame.face
        .depthSlice = frame.depthSlice
        .isSrgb     = isSrgb
        .hasAlpha   = hasAlpha
        .alphaMode  = alphaMode
        .blocks.add(data)

        // The CPU decoder returns bottom-up pixels. Convert complete block rows so direct GPU
        // upload has the same orientation; partial final block rows require CPU decoding. BC6H, BC7,
        // ASTC, and ETC2 blocks cannot reverse their rows in place, so they keep the source
        // orientation for the CPU decoder.
        .sourceTopDown = sourceTopDown
        if sourceTopDown and .format.canFlipRows(cast(u32, .height))
        {
            .flipRows()
            .sourceTopDown = false
        }
    }

    // Encodes `image` as GPU blocks of `format`, the first row of blocks at the top of the image,
    // as GPU APIs read them.
    //
    // BC1 encodes RGB with opaque alpha, ignoring the source alpha. BC4 encodes red and BC5
    // encodes red and green as unsigned linear samples. BC7 encodes all four channels.
    // Each BC7 block is fitted in mode 6, one line of RGBA colors along the
    // principal axis of its texels refined by least squares, which keeps smooth color and alpha
    // within a few codes; a block that line does not fit tries two lines of colors over a
    // partition of its texels (modes 1 and 3) when it is opaque, a separate line of alpha
    // (mode 5) and two lines of RGBA colors (mode 7) otherwise, and keeps the mode of least
    // error. An opaque block decodes to alpha 255 and a transparent one to alpha 0 exactly. The
    // image is read as RGBA8. BC4 and BC5 also read RGB8 and Gray8 directly. Texels past an edge
    // that is not a multiple of four repeat the last column or row. Linear light keeps its sample
    // values. BC6H encodes RGB as unsigned or signed half floats in one subset per block, read as
    // RGBAF16 without alpha; it writes the same blocks as [[GpuTextureEncoder.encodeBc6h]]. Runs of blocks are encoded
    // in parallel on the runtime pool. Another format fails with
    // [[Core.Errors.UnsupportedFormatError]], an empty image with
    // [[Core.Errors.InvalidFormatError]].
    func encode(image: Image, format: CompressedTextureFormat)->CompressedTextureSource fail
    {
        return try encodeImage(image, format)
    }

    // Encodes opaque BC1 and measures its RGB error in 8-bit channel codes.
    //
    // Returns the same owned blocks as [[CompressedTextureSource.encode]] with BC1.
    // The metrics are the largest absolute channel error and the sum of squared RGB
    // channel errors between the source converted to RGBA8 and the encoded colors.
    // Alpha and any texels replicated to fill edge blocks are excluded. An empty
    // image fails with [[Core.Errors.InvalidFormatError]].
    func encodeBc1(image: Image)->struct {texture: CompressedTextureSource, maxChannelError: u8, squaredError: u64} fail
    {
        var error:  TextureBlocks.Bc1Error
        var result: #returntype
        result.texture         = try encodeImage(image, .BC1, ref error)
        result.maxChannelError = error.maxChannelError
        result.squaredError    = error.squaredError
        return result
    }

    // Encoder output is already top first, including complete rows that an import would flip.
    internal func encodedLevel(image: Image, format: CompressedTextureFormat)->CompressedTextureSource
    {
        var result: #returntype
        result.format        = format
        result.width         = image.width
        result.height        = image.height
        result.hasAlpha      = format == .BC7 and image.pixelFormat.hasAlpha()
        result.alphaMode     = format == .BC7 ? image.alphaMode : .Straight
        result.sourceTopDown = true
        return result
    }

    private func encodeImage(image: Image, format: CompressedTextureFormat, error: maybe *TextureBlocks.Bc1Error = null)->CompressedTextureSource fail
    {
        if format == .BC6HUnsigned or format == .BC6HSigned
        {
            let bytes  = try compressedBlockByteCount(format, image.width, image.height)
            var result = encodedLevel(image, format)
            result.blocks.resize(bytes)
            var converted: Image
            var source = ref image
            if image.pixelFormat != .RGBAF16
            {
                converted = image.convertedSamplesTo(.RGBAF16)
                source    = ref converted
            }

            encodeBc6hBlocks(source, result.blocks.toSlice(), format == .BC6HSigned)
            return result
        }

        if format != .BC1 and format != .BC4 and format != .BC5 and format != .BC7
        {
            fail UnsupportedFormatError{"the texture encoder supports BC1, BC4, BC5, BC6H, and BC7"}
        }

        let byteCount = try compressedBlockByteCount(format, image.width, image.height)
        var result    = encodedLevel(image, format)
        let channels  = format == .BC4 or format == .BC5
        if channels
        {
            #[Swag.Trusted("The channel encoder stores eight bytes per plane for every block, including partial edges")]
            {
                result.blocks.resizeUninitialized(byteCount)
            }
        }
        else
        {
            result.blocks.resize(byteCount)
        }

        let direct = channels and (image.pixelFormat == .RGB8 or image.pixelFormat == .Gray8)
        if image.pixelFormat == .RGBA8 or direct
        {
            encodeBlocks(ref image, format, result.blocks.toSlice(), error)
        }
        else
        {
            let converted = image.convertedSamplesTo(.RGBA8)
            encodeBlocks(ref converted, format, result.blocks.toSlice(), error)
        }

        return result
    }

    // Encodes the red and green channels of `image` as a BC5 plane followed by a BC4 plane
    // of blue samples. Both planes start at the top row of blocks and repeat edge texels
    // to fill partial blocks. The first two thirds of the returned bytes hold BC5.
    // Converts to RGBA8 if needed and ignores alpha. An empty image fails with
    // [[Core.Errors.InvalidFormatError]].
    func encodeNormalPlanes(image: Image)->Array!{u8} fail
    {
        let blueBytes = try compressedBlockByteCount(.BC4, image.width, image.height)
        var result: #returntype
        #[Swag.Trusted("Each block writes sixteen bytes of BC5 and eight bytes of BC4 before either plane is read")]
        {
            result.resizeUninitialized(blueBytes * 3)
        }

        let planes = Swag.splitAt(result.toSlice(), blueBytes * 2)
        if image.pixelFormat == .RGBA8
        {
            TextureBlocks.encodeBlocks!{CompressedTextureFormat.BC5, true}(ref image, planes.before, blue: planes.after)
        }
        else
        {
            let converted = image.convertedSamplesTo(.RGBA8)
            TextureBlocks.encodeBlocks!{CompressedTextureFormat.BC5, true}(ref converted, planes.before, blue: planes.after)
        }

        return result
    }

    private func encodeChannels!{FORMAT: CompressedTextureFormat}(image: *const Image, output: [..] u8)
    {
        switch image.pixelFormat
        {
        case .Gray8: TextureBlocks.encodeBlocks!{FORMAT, false, false, 1}(image, output)
        case .RGB8:  TextureBlocks.encodeBlocks!{FORMAT, false, false, 3}(image, output)
        default:     TextureBlocks.encodeBlocks!{FORMAT}(image, output)
        }
    }

    private func encodeBlocks(image: *const Image, format: CompressedTextureFormat, output: [..] u8, error: maybe *TextureBlocks.Bc1Error)
    {
        if error
        {
            TextureBlocks.encodeBlocks!{CompressedTextureFormat.BC1, false, true}(image, output, error)
            return
        }

        switch format
        {
        case .BC1: TextureBlocks.encodeBlocks!{CompressedTextureFormat.BC1}(image, output)
        case .BC4: encodeChannels!{CompressedTextureFormat.BC4}(image, output)
        case .BC5: encodeChannels!{CompressedTextureFormat.BC5}(image, output)
        case .BC7: TextureBlocks.encodeBlocks!{CompressedTextureFormat.BC7}(image, output)
        default:   Swag.assert(false)
        }
    }

    // Decodes the owned blocks into an RGBA8 image, or an RGBF16 image for BC6H.
    //
    // BC4 replicates its unsigned red-channel samples to RGB and sets alpha to 255.
    // BC5 preserves unsigned red and green samples, sets blue to 0, and sets alpha to 255.
    // BC6H decodes its HDR color samples to linear RGB half floats; unsigned blocks have no negative values.
    // BC7 decodes its mode-coded color and alpha samples to RGBA.
    // ASTC4x4 decodes LDR blocks as the LDR profile defines for UNORM8 output, ignoring an sRGB
    // label. Illegal blocks, HDR endpoint modes, and HDR void-extent blocks decode to opaque magenta.
    // ETC2RGB decodes the ETC1, T, H, and planar modes with alpha 255. ETC2RGBA adds the
    // samples of its EAC alpha block.
    mtd const decode()->Image fail
    {
        var format: TextureBlocks.Format
        switch #complete .format
        {
        case .BC1:          format = .BC1
        case .BC2:          format = .BC2
        case .BC3:          format = .BC3
        case .BC4:          format = .BC4
        case .BC5:          format = .BC5
        case .BC6HUnsigned: format = .BC6HUnsigned
        case .BC6HSigned:   format = .BC6HSigned
        case .BC7:          format = .BC7
        case .ASTC4x4:      format = .ASTC4x4
        case .ETC2RGB:      format = .ETC2RGB
        case .ETC2RGBA:     format = .ETC2RGBA
        }

        var image: #returntype
        image.init(.width, .height, TextureBlocks.decodedFormat(format), .alphaMode)
        image.setColorEncoding(TextureBlocks.colorEncoding(format))
        image.allocPixels()
        try TextureBlocks.decode(ref image, .blocks.toSlice(), format, .sourceTopDown)
        if .format == .BC1 and not .hasAlpha
        {
            let pixels = image.pixels.toSlice()
            let count  = cast(u64, image.width) * cast(u64, image.height)
            for index in count
            {
                pixels[index * 4 + 3] = 255
            }
        }

        return image
    }

    // Creates a renderer-owned texture, uploading the blocks directly when the backend supports
    // their format.
    //
    // Backends without the optional compressed-texture capability decode the blocks to an image
    // and use [[Pixel.IRenderer.addImage]]. [[Pixel.RenderGpu]] uploads BC1 to BC5 and BC7 blocks
    // directly, top-down or bottom-up, where the driver supports them. BC6H, ASTC, ETC2,
    // sRGB-labelled, premultiplied, and opaque RGB BC1 sources use the fallback to preserve the
    // current [[Pixel.Texture]] sampling and alpha contract. The returned texture belongs to
    // `renderer`; this source remains owned by the caller.
    mtd upload(renderer: IRenderer)->Texture fail
        where ends renderer
    {
        if renderer is ICompressedTextureRenderer as compressedRenderer
        {
            let texture = compressedRenderer.addCompressedImage(cast(*const CompressedTextureSource, me))
            if texture.isValid()
            {
                return texture
            }
        }

        let image   = try .decode()
        let texture = renderer.addImage(#move image)
        if not texture.isValid()
        {
            fail RenderResourceError{"renderer could not upload the compressed texture"}
        }

        return texture
    }
}
