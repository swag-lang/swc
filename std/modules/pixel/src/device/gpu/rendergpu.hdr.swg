#global #[Swag.StrictSafety]

using Core, Core.Math, Core.Math.Simd

private func hdrUniforms(view: *const HdrPlanarView, images: GpuHdrTexture, color: HdrColor)->DeviceShaders.HdrPush
{
    // Each R16_UNORM plane supplies fractions of 65535. Pixel uses the low bits of each sample.
    let luma   = sampleLevels(view.bitDepth, view.studioRange, isChroma: false)
    let chroma = sampleLevels(view.chromaBitDepth, view.studioRange, isChroma: view.matrix != .Identity)
    var toSrgb = color.toSrgb
    for row in 3
    {
        for column in 3
        {
            toSrgb.m[row, column] *= color.scale
        }
    }

    let planes = images.planes
    return {
        levels: [65535 * luma.scale, luma.zero * luma.scale, 65535 * chroma.scale, chroma.zero * chroma.scale],
        toCoded: view.codedMatrix(), toSrgb: toSrgb, luminance: color.luminance,
        luma: planes.luma.descriptor.index, chromaB: planes.chromaB.descriptor.index, chromaR: planes.chromaR.descriptor.index,
        opacity: planes.opacity.descriptor.index, opacityScale: view.alpha ? 65535 / cast(f32, (1_u32 << view.alphaBitDepth) - 1) : 0,
        systemGamma: view.transfer == .Hlg ? color.system : 0, halfAxes: images.halfAxes}
}

internal impl RenderGpu
{
    mtd addHdrTexture(view: *const HdrPlanarView)->Texture fail
        where ends .hdrTextures
        where ends .textures
    {
        if not view.isValidLayout()
        {
            fail RenderResourceError{"the HDR planes have an invalid layout"}
        }

        let color  = try HdrColor.create(view.transfer, view.primaries)
        let planes = try .createVideoPlanes(view, .R16Unorm)
        defer #fail .dropVideoPlanes(planes)
        var output = try .createNativeTexture(view.width, view.height, [], true, false, .Rgba8)
        defer #fail .dropNativeTexture(output)
        let images = GpuHdrTexture{planes, videoHalfAxes(view.chromaShift, view.fullHeightChroma)}
        try .renderHdrTexture(output, images, view, color)

        // The native image is renderable for the display conversion, but Pixel owns it as a texture.
        output.renderable = false
        let id = .registerNativeTexture(output)
        #[Swag.Trusted("The device is borrowed from the caller of 'create' and never lives in the storage of this table")]
        {
            .hdrTextures.add(id, images)
        }
        var result: Texture
        result.attach(cast(TextureHandle, id), view.alpha ? .RGBA8 : .RGB8, view.width, view.height, .generation)
        return result
    }

    mtd updateHdrTexture(texture: Texture, view: *const HdrPlanarView) fail
    {
        let output        = try .resolveTexture(texture)
        let entry         = .hdrTextures.tryFind(cast(u64, texture.handle))
        let halfAxes: u32 = videoHalfAxes(view.chromaShift, view.fullHeightChroma)
        if not entry or
           not view.isValidLayout() or
           texture.width != view.width or
           texture.height != view.height or
           texture.pixelFormat != (view.alpha ? PixelFormat.RGBA8 : PixelFormat.RGB8) or
           entry.value.halfAxes != halfAxes
        {
            fail RenderResourceError{"the HDR frame does not match the texture"}
        }

        let color = try HdrColor.create(view.transfer, view.primaries)
        try .renderHdrTexture(output, entry.value, view, color)
    }

    mtd renderHdrTexture(output: GpuTexture, images: GpuHdrTexture, view: *const HdrPlanarView, color: HdrColor) fail
    {
        let device   = unwrap .device
        let pipeline = try .pipelineFor({.Hdr, .Opaque, .All, .Rgba8})
        var upload   = try .videoUpload(images.planes)
        var list: Gpu.CommandList
        try .stageVideoFrame(ref list, ref upload, images.planes, view)
        .recordConversion(ref list, output, pipeline, hdrUniforms(view, images, color))
        discard try device.submit({lists: [ref list]})
    }
}
