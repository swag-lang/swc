#global #[Swag.StrictSafety]
#global public

using Pixel

private var g_ImageListRevision: Swag.AtomicValue!{u64}

private func nextImageListRevision()->u64 => g_ImageListRevision.add(1) + 1

// Describes a texture atlas split into equally sized animation or icon frames.
struct ImageList
{
    // The atlas and how it is cut into frames. `set` establishes all four together, so a frame
    // index always addresses a region the texture really has.

    public readonly
    {
        texture:     Texture     // Atlas holding every frame.
        frameCount:  s32         // Number of addressable frames in the atlas.
        frameWidth:  s32         // Width of one frame, in pixels.
        frameHeight: s32         // Height of one frame, in pixels.
    }

    internal revision: u64     // Changes when callers replace or release this descriptor.
}

impl ImageList
{
    #[Swag.Inline]
    {
        // Returns the number of complete frame columns, or zero when the frame width is invalid.
        mtd const columnCount()->s32 => .frameWidth > 0 ? .texture.width / .frameWidth : 0

        // Returns the number of complete frame rows, or zero when the frame height is invalid.
        mtd const rowCount()->s32 => .frameHeight > 0 ? .texture.height / .frameHeight : 0

        // Reports whether the atlas and frame geometry are valid.
        mtd const isValid()->bool => .texture.isValid() and .frameCount > 0
    }

    // Creates a frame atlas descriptor.
    //
    // Zero frame dimensions select the corresponding texture dimension. A zero
    // `frameCount` exposes every complete cell, in row-major order.
    func create(texture: Texture, frameWidth = 0, frameHeight = 0, frameCount = 0)->ImageList
    {
        var result: #returntype
        result.set(texture, frameWidth, frameHeight, frameCount)
        return result
    }

    // Replaces the atlas descriptor after validating its frame geometry.
    mtd set(texture: Texture, frameWidth = 0, frameHeight = 0, frameCount = 0)
    {
        Swag.assert(texture.isValid(), "texture is invalid")

        let resolvedWidth  = frameWidth != 0 ? frameWidth : texture.width
        let resolvedHeight = frameHeight != 0 ? frameHeight : texture.height
        Swag.assert(resolvedWidth > 0 and resolvedWidth <= texture.width, "invalid frame width")
        Swag.assert(resolvedHeight > 0 and resolvedHeight <= texture.height, "invalid frame height")

        let capacity      = (texture.width / resolvedWidth) * (texture.height / resolvedHeight)
        let resolvedCount = frameCount != 0 ? frameCount : capacity
        Swag.assert(resolvedCount > 0 and resolvedCount <= capacity, "invalid frame count")

        .texture     = texture
        .frameWidth  = resolvedWidth
        .frameHeight = resolvedHeight
        .frameCount  = resolvedCount
        .revision    = nextImageListRevision()
    }

    // Releases the atlas back to the renderer that created it, and empties the list.
    //
    // Call this before pointing the list at another atlas, or the previous texture leaks in the
    // renderer.
    mtd release(renderer: IRenderer)
        where ends renderer
    {
        let revision = nextImageListRevision()
        if .texture.isValid()
        {
            renderer.removeTexture(ref .texture)
        }

        Swag.init(me, 1)
        .revision = revision
    }

    // Replaces only the renderer texture while preserving icons that borrow this list.
    internal mtd replace(renderer: IRenderer, texture: Texture, frameWidth = 0, frameHeight = 0, frameCount = 0)
        where ends renderer
    {
        let revision = .revision != 0 ? .revision : nextImageListRevision()
        if .texture.isValid()
        {
            renderer.removeTexture(ref .texture)
        }

        .set(texture, frameWidth, frameHeight, frameCount)
        .revision = revision
    }
}
