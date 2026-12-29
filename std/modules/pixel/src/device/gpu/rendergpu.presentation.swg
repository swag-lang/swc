#global #[Swag.StrictSafety]

using Core

public impl RenderGpu
{
    // Returns the sampled descriptor of a texture registered on this renderer.
    //
    // Commands that use it run on the renderer's device while the texture lives. Fails when the
    // texture belongs to another renderer or has been removed. The renderer owns the descriptor.
    mtd const textureDescriptor(texture: Texture)->Gpu.Descriptor fail
    {
        return (try .resolveTexture(texture)).descriptor
    }

    // Borrows a sampled SDR color attachment of a target on this renderer's device.
    //
    // The painter samples the target directly. Submit its transition to `.ShaderRead` before
    // painting. Set `bottomUp` when its first stored row is the bottom of the picture. Keep it alive until removing the wrapper with [[Pixel.IRenderer.removeTexture]].
    // The renderer owns the descriptor and the caller owns the target.
    mtd borrowTargetColor(target: Gpu.TargetHandle, color: u32 = 0, bottomUp: bool = false)->Texture fail
        where ends .textures
    {
        let device = .device
        if not device
        {
            fail RenderResourceError{"a sampled target needs an open GPU renderer"}
        }

        let desc = try device.targetDesc(target)
        if color >= desc.colorCount
        {
            fail RenderResourceError{"a sampled target color index is out of range"}
        }

        let format = desc.colorFormat(color)
        if format != .Rgba8 and format != .Bgra8
        {
            fail RenderResourceError{"a sampled target needs RGBA8 or BGRA8 SDR color"}
        }

        let descriptor = try device.createTargetColorDescriptor(target, color)
        let width      = cast(s32, desc.width)
        let height     = cast(s32, desc.height)
        .nextTexture += 1
        #[Swag.Trusted("The device is borrowed from the caller of 'create' and never lives in the storage of a table of the renderer")]
        {
            .textures.add(.nextTexture, GpuTexture{descriptor: descriptor, width: width, height: height, bottomUp: bottomUp, format: format})
        }


        var result: Texture
        let pixelFormat = format == .Bgra8 ? PixelFormat.BGRA8 : PixelFormat.RGBA8
        result.attach(cast(TextureHandle, .nextTexture), pixelFormat, width, height, .generation)
        return result
    }
}
