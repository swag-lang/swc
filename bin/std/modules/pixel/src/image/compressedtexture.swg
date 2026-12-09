#global public

using Core, Core.Errors

// GPU block format preserved by a compressed texture source.
public enum CompressedTextureFormat
{
    BC3 // Four-by-four DXT5 blocks with interpolated alpha.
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
        format:     CompressedTextureFormat = .BC3 // Block encoding used by the owned payload.
        width:      s32                      // Subresource width in texels.
        height:     s32                      // Subresource height in texels.
        level:      u32                      // Zero-based mip level in the source container.
        layer:      u32                      // Zero-based array or document layer.
        face:       u32                      // Cube face in +X, -X, +Y, -Y, +Z, -Z order.
        depthSlice: u32                      // Zero-based depth slice at this mip level.
        isSrgb:     bool                     // Whether the source container labels the blocks as sRGB.
        alphaMode:  AlphaMode                // Alpha association declared by the source container.
    }

    blocks: Array!{u8}
    internal sourceTopDown: bool
}

// Number of bytes in a BC3 image with positive texel dimensions.
internal func bc3ByteCount(width, height: s32)->u64 fail
{
    if width <= 0 or height <= 0
    {
        fail InvalidFormatError{"compressed texture dimensions must be positive"}
    }

    let columns = (cast(u64, width) + 3) / 4
    let rows    = (cast(u64, height) + 3) / 4
    return columns * rows * 16
}

impl CompressedTextureSource
{
    // Returns a read-only view of the owned BC3 block payload.
    //
    // The view remains valid while this source stays alive and unchanged.
    mtd const data()->[..] const u8 => .blocks.toSlice()

    internal mtd const retainedCapacity()->u64 => .blocks.capacity

    internal mtd initialize(frame: ImageFrameInfo, isSrgb: bool, alphaMode: AlphaMode,
                            sourceTopDown: bool, data: [..] const u8) fail
    {
        let expected = try bc3ByteCount(frame.width, frame.height)
        if data.count != expected
        {
            fail InvalidFormatError{"compressed texture payload size disagrees with its dimensions"}
        }

        .width      = frame.width
        .height     = frame.height
        .level       = frame.level
        .layer       = frame.layer
        .face        = frame.face
        .depthSlice  = frame.depthSlice
        .isSrgb      = isSrgb
        .alphaMode   = alphaMode
        .blocks.add(data)

        // The CPU decoder returns bottom-up pixels. Convert complete block rows so direct GPU
        // upload has the same orientation; partial final block rows require CPU decoding.
        if sourceTopDown and .height % 4 == 0
        {
            let columns = (cast(u64, .width) + 3) / 4
            let rows    = cast(u64, .height) / 4
            let bytes   = .blocks.storage()
            for row in 0 until rows / 2
            {
                let opposite = rows - row - 1
                for column in columns
                {
                    let first  = (row * columns + column) * 16
                    let second = (opposite * columns + column) * 16
                    for byte in 0 until 16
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
                let address = bytes + block * 16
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

    // Decodes the owned BC3 blocks into an RGBA8 image.
    mtd const decode()->Image fail
    {
        var image: #returntype
        image.init(.width, .height, .RGBA8, .alphaMode)
        image.allocPixels()
        try TextureBlocks.decode(ref image, .blocks.toSlice(), .BC3, .sourceTopDown)
        return image
    }

    // Creates a renderer-owned texture, uploading BC3 directly when the backend supports it.
    //
    // Backends without the optional compressed-texture capability decode the blocks to an image
    // and use [[Pixel.IRenderer.addImage]]. sRGB-labelled or premultiplied sources also use that
    // fallback so the current [[Pixel.Texture]] sampling and alpha contract is preserved. The
    // returned texture belongs to `renderer`; this source remains owned by the caller.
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
