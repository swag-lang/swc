#global public

using Core, Core.Errors

// GPU block format preserved by a compressed texture source.
public enum CompressedTextureFormat
{
    BC1 // Four-by-four DXT1 blocks with optional one-bit alpha.
    BC2 // Four-by-four DXT3 blocks with explicit alpha.
    BC3 // Four-by-four DXT5 blocks with interpolated alpha.
    BC4 // Four-by-four unsigned single-channel blocks.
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
        format:     CompressedTextureFormat = .BC3 // Block encoding used by the owned payload; BC4 decodes to opaque grayscale.
        width:      s32                      // Subresource width in texels.
        height:     s32                      // Subresource height in texels.
        level:      u32                      // Zero-based mip level in the source container.
        layer:      u32                      // Zero-based array or document layer.
        face:       u32                      // Cube face in +X, -X, +Y, -Y, +Z, -Z order.
        depthSlice: u32                      // Zero-based depth slice at this mip level.
        isSrgb:     bool                     // Whether the source container labels the blocks as sRGB.
        hasAlpha:   bool                     // Whether the source format declares alpha samples; BC4 is single-channel and opaque.
        alphaMode:  AlphaMode                // Alpha association declared by the source container.
    }

    blocks: Array!{u8}
    internal sourceTopDown: bool
}

// Number of bytes in a supported BC image with positive texel dimensions.
internal func compressedBlockByteCount(format: CompressedTextureFormat, width, height: s32)->u64 fail
{
    if width <= 0 or height <= 0
    {
        fail InvalidFormatError{"compressed texture dimensions must be positive"}
    }

    let columns = (cast(u64, width) + 3) / 4
    let rows    = (cast(u64, height) + 3) / 4
    let bytes   = format == .BC1 or format == .BC4 ? 8_u64 : 16_u64
    return columns * rows * bytes
}

// Maximum supported payload size for an image with these dimensions; BC2/BC3 use 16 bytes per block.
internal func compressedTextureMaxByteCount(width, height: s32)->u64 fail
{
    return try compressedBlockByteCount(.BC3, width, height)
}

impl CompressedTextureSource
{
    // Returns a read-only view of the owned BC1, BC2, BC3, or BC4 block payload.
    //
    // The view remains valid while this source stays alive and unchanged.
    mtd const data()->[..] const u8 => .blocks.toSlice()

    internal mtd const retainedCapacity()->u64 => .blocks.capacity

    internal mtd initialize(format: CompressedTextureFormat, frame: ImageFrameInfo, isSrgb, hasAlpha: bool, alphaMode: AlphaMode,
                            sourceTopDown: bool, data: [..] const u8) fail
    {
        let expected = try compressedBlockByteCount(format, frame.width, frame.height)
        if data.count != expected
        {
            fail InvalidFormatError{"compressed texture payload size disagrees with its dimensions"}
        }

        .width      = frame.width
        .height     = frame.height
        .format     = format
        .level       = frame.level
        .layer       = frame.layer
        .face        = frame.face
        .depthSlice  = frame.depthSlice
        .isSrgb      = isSrgb
        .hasAlpha    = hasAlpha
        .alphaMode   = alphaMode
        .blocks.add(data)

        // The CPU decoder returns bottom-up pixels. Convert complete block rows so direct GPU
        // upload has the same orientation; partial final block rows require CPU decoding.
        if sourceTopDown and .height % 4 == 0
        {
            let columns = (cast(u64, .width) + 3) / 4
            let rows    = cast(u64, .height) / 4
            let blockSize = .format == .BC1 or .format == .BC4 ? 8_u64 : 16_u64
            let bytes   = .blocks.storage()
            for row in 0 until rows / 2
            {
                let opposite = rows - row - 1
                for column in columns
                {
                    let first  = (row * columns + column) * blockSize
                    let second = (opposite * columns + column) * blockSize
                    for byte in blockSize
                    {
                        let offset = cast(u64, byte)
                        let value  = bytes[first + offset]
                        bytes[first + offset]  = bytes[second + offset]
                        bytes[second + offset] = value
                    }
                }
            }

            for block in 0 until columns * rows
            {
                let address = bytes + block * blockSize
                if .format == .BC1
                {
                    // The four bytes after the two RGB565 endpoints contain four rows of
                    // two-bit color indices. Reverse those rows within the block.
                    let indices = cast(u32, address[4]) |
                                  (cast(u32, address[5]) << 8) |
                                  (cast(u32, address[6]) << 16) |
                                  (cast(u32, address[7]) << 24)
                    let flipped = ((indices & 0x000000FF) << 24) |
                                  ((indices & 0x0000FF00) << 8) |
                                  ((indices & 0x00FF0000) >> 8) |
                                  ((indices & 0xFF000000) >> 24)
                    for byte in 0 until 4
                    {
                        address[4 + byte] = cast(u8, flipped >> (byte * 8))
                    }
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

                    let indices = cast(u32, address[12]) |
                                  (cast(u32, address[13]) << 8) |
                                  (cast(u32, address[14]) << 16) |
                                  (cast(u32, address[15]) << 24)
                    let flipped = ((indices & 0x000000FF) << 24) |
                                  ((indices & 0x0000FF00) << 8) |
                                  ((indices & 0x00FF0000) >> 8) |
                                  ((indices & 0xFF000000) >> 24)
                    for byte in 0 until 4
                    {
                        address[12 + byte] = cast(u8, flipped >> (byte * 8))
                    }
                    continue
                }

                if .format == .BC4
                {
                    // BC4 stores one endpoint pair followed by four three-bit index rows.
                    var indices = 0_u64
                    for byte in 0 until 6
                    {
                        indices |= cast(u64, address[2 + byte]) << (byte * 8)
                    }

                    let flipped = ((indices & 0xFFF_u64) << 36) |
                                  ((indices & (0xFFF_u64 << 12)) << 12) |
                                  ((indices & (0xFFF_u64 << 24)) >> 12) |
                                  ((indices & (0xFFF_u64 << 36)) >> 36)
                    for byte in 0 until 6
                    {
                        address[2 + byte] = cast(u8, flipped >> (byte * 8))
                    }
                    continue
                }

                var alpha = 0_u64
                for byte in 0 until 6
                {
                    alpha |= cast(u64, address[2 + byte]) << (byte * 8)
                }

                let alphaFlipped = ((alpha & 0xFFF_u64) << 36) |
                                   ((alpha & (0xFFF_u64 << 12)) << 12) |
                                   ((alpha & (0xFFF_u64 << 24)) >> 12) |
                                   ((alpha & (0xFFF_u64 << 36)) >> 36)
                for byte in 0 until 6
                {
                    address[2 + byte] = cast(u8, alphaFlipped >> (byte * 8))
                }

                let color = cast(u32, address[12]) |
                             (cast(u32, address[13]) << 8) |
                             (cast(u32, address[14]) << 16) |
                             (cast(u32, address[15]) << 24)
                let colorFlipped = ((color & 0x000000FF) << 24) |
                                   ((color & 0x0000FF00) << 8) |
                                   ((color & 0x00FF0000) >> 8) |
                                   ((color & 0xFF000000) >> 24)
                for byte in 0 until 4
                {
                    address[12 + byte] = cast(u8, colorFlipped >> (byte * 8))
                }
            }

            .sourceTopDown = false
        }
        else
        {
            .sourceTopDown = sourceTopDown
        }
    }

    // Decodes the owned BC1, BC2, BC3, or BC4 blocks into an RGBA8 image.
    //
    // BC4 replicates its unsigned red-channel samples to RGB and sets alpha to 255.
    mtd const decode()->Image fail
    {
        var image: #returntype
        image.init(.width, .height, .RGBA8, .alphaMode)
        image.allocPixels()
        var format: TextureBlocks.Format
        switch #complete .format
        {
        case .BC1: format = .BC1
        case .BC2: format = .BC2
        case .BC3: format = .BC3
        case .BC4: format = .BC4
        }
        try TextureBlocks.decode(ref image, .blocks.toSlice(), format, .sourceTopDown)
        if .format == .BC1 and not .hasAlpha
        {
            let pixels = image.pixels.storage()
            let count  = cast(u64, image.width) * cast(u64, image.height)
            for index in count
            {
                pixels[index * 4 + 3] = 255
            }
        }
        return image
    }

    // Creates a renderer-owned texture, uploading BC1, BC2, or BC3 directly when the backend supports it.
    //
    // Backends without the optional compressed-texture capability decode the blocks to an image
    // and use [[Pixel.IRenderer.addImage]]. BC4, sRGB-labelled, premultiplied, top-down, and opaque RGB
    // BC1 sources also use that fallback to preserve the current [[Pixel.Texture]] sampling and
    // alpha contract. The returned texture belongs to `renderer`; this source remains owned by the caller.
    mtd upload(renderer: IRenderer)->Texture fail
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
