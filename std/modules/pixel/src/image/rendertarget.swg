#global #[Swag.StrictSafety]
#global public

#[Swag.Strict]
alias RenderTargetHandle = u64     // Opaque renderer framebuffer identifier.
const InvalidRenderTargetHandle: RenderTargetHandle = cast(RenderTargetHandle, 0)     // Sentinel that identifies no framebuffer.

#[Swag.Strict]
alias RenderTargetSurfaceHandle = u64     // Opaque renderer depth/stencil-surface identifier.
const InvalidRenderTargetSurfaceHandle: RenderTargetSurfaceHandle = cast(RenderTargetSurfaceHandle, 0)     // Sentinel that identifies no surface.

// Identifies an off-screen color target and its optional depth/stencil surface.
//
// Handles are owned by the renderer that created the target. A `RenderTarget`
// value is a lightweight descriptor; renderer operations control allocation and
// release of the underlying graphics resources.
struct RenderTarget
{
    public readonly
    {
        handle:       RenderTargetHandle            // Renderer-owned target handle.
        colorBuffer:  Texture     // Texture receiving color output.
        depthStencil: RenderTargetSurfaceHandle     // Renderer-owned depth/stencil surface, or the invalid handle.
    }

    internal
    {
        paintAlpha:    bool     // Whether alpha requires a separate resolve pass.
        paintAlphaIdx: u64      // Renderer sequence number associated with the alpha resolve state.
        poolUsed:      bool     // Whether a borrower returned this target during the current frame.
    }
}

internal impl RenderTarget
{
    // Keep tiny scratch images small, then grow in 64-pixel steps for window-sized layers.
    func pooledExtent(size: s32)->u32
    {
        let extent = cast(u32, size)
        if extent <= 64
        {
            return Core.Math.roundUpToPowerOf2(extent)
        }

        let rounded = (cast(u64, extent) + 63) & ~63_u64
        return rounded <= Swag.S32.Max ? cast(u32, rounded) : 0
    }

    // Establishes a descriptor for resources created by a renderer.
    mtd attach(handle: RenderTargetHandle, textureHandle: TextureHandle, pixelFormat: PixelFormat, width, height: s32, generation: TextureGeneration = {}, depthStencil = InvalidRenderTargetSurfaceHandle)
    {
        .handle       = handle
        .depthStencil = depthStencil
        .colorBuffer.attach(textureHandle, pixelFormat, width, height, generation)
    }

    // Invalidates a descriptor after its renderer has released the resources.
    mtd clear()
    {
        Swag.init(me, 1)
    }
}
