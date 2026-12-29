#global #[Swag.StrictSafety]

using Core, Core.Math, Core.Math.Simd

enum GpuLayerEffect
{
    None
    Blur
    Resolve
    Backdrop
}

struct GpuLayerFilter
{
    kind:     GpuLayerEffect
    radius:   f32
    vertical: bool
    factor:   s32
    backdrop: BackdropPass
}

impl GpuPaintRecording
{
    mtd const filterMapping(bottomUp: bool)->DeviceShaders.TextureMapping
    {
        var mapping = .mapping(false)
        if .source == .AtlasRect
        {
            let rect = .brush.textureRect
            let edge:   F32x2 = [rect.x, rect.y]
            let extent: F32x2 = [rect.z - rect.x, rect.w - rect.y]
            mapping.scale  *= extent
            mapping.offset = edge + mapping.offset * extent
        }

        if bottomUp
        {
            mapping.scale.y  = -mapping.scale.y
            mapping.offset.y = 1 - mapping.offset.y
        }

        return mapping
    }

    mtd drawFilter(renderer: *RenderGpu, draw: *const GpuPaintDraw, blend: Gpu.BlendMode, mask: Gpu.ColorWriteMask) fail
        where ends .list
    {
        if draw.brush.source == .Solid or
           draw.brush.source == .Linear or
           draw.brush.source == .Radial or
           draw.brush.source == .Sweep
        {
            fail RenderResourceError{"a layer filter needs a source texture"}
        }

        let filter = draw.filter
        switch filter.kind
        {
        case .None:
            break

        case .Blur:
            let verticalStep = draw.bottomUp ? draw.texel.y : -draw.texel.y
            let step: F32x2  = filter.vertical ? [0, verticalStep] : [draw.texel.x, 0]
            .selectPipeline(try renderer.pipelineFor({.Blur, blend, mask, .surface.format}))
            .list.setPushConstants(DeviceShaders.BlurPush{draw.brush, step, filter.radius})

        case .Resolve:
            .selectPipeline(try renderer.pipelineFor({.Resolve, blend, mask, .surface.format}))
            .list.setPushConstants(DeviceShaders.ResolvePush{draw.brush, filter.factor, draw.bottomUp ? 1 : 0})

        case .Backdrop:
            let params = filter.backdrop
            if params.height <= 0 or params.width <= 0 or params.mode < 0 or params.mode > 4
            {
                fail RenderResourceError{"backdrop source size or mode is invalid"}
            }

            const Modes = [DeviceShaders.BackdropMode.GaussianHorizontal, .GaussianVertical, .KawaseDown, .KawaseUp, .Material]
            let tint = params.tint.toVector4()
            .selectPipeline(try renderer.pipelineFor({.Backdrop, blend, mask, .surface.format}))
            .list.setPushConstants(DeviceShaders.BackdropPush{
                brush: draw.brush, sourceSize: [cast(f32, params.width), cast(f32, params.height)], texel: draw.texel,
                radius: params.radius, saturation: params.saturation, tint: [tint.x, tint.y, tint.z, tint.w],
                mode: Modes[params.mode]})
        }
    }

    mtd captureBackdrop(renderer: *RenderGpu, capture: GpuTexture, rect: Math.Rectangle) fail
        where ends .list
    {
        let source = .surface
        if capture.handle == source.handle or
           rect.isEmpty() or
           rect.x < 0 or
           rect.y < 0 or
           rect.right() > source.width or
           rect.bottom() > source.height or
           rect.width > capture.width or
           rect.height > capture.height
        {
            fail RenderResourceError{"backdrop capture does not fit its textures"}
        }

        .switchSurface(capture)
        .enterPass()
        .setScissor({0, 0, cast(u32, rect.width), cast(u32, rect.height)})
        .selectPipeline(try renderer.pipelineFor({.Capture, .Opaque, .All, capture.format}))
        .list.setPushConstants(DeviceShaders.CapturePush{
            origin: [cast(s32, rect.x), cast(s32, rect.y)], texture: source.descriptor.index})
        .list.draw(3)
        .switchSurface(source)
    }

    mtd replayAlpha(renderer: *RenderGpu) fail
        where ends .list
        where ends .alphaDraws
    {
        // Clear only alpha, retaining the already composited RGB. Replay each draw's
        // transformed geometry and clip with a maximum equation for the coverage plane.
        try .clearCoverage(renderer, {0, 0, cast(u32, .surface.width), cast(u32, .surface.height)})
        for ref draw in .alphaDraws.toSlice()[.alphaStart until .alphaDraws.count]
        {
            try .emitDraw(renderer, draw, .Maximum, .Alpha)
        }

        #[Swag.Trusted("The command list comes from the frame ring of the device, and never lives in the storage of 'alphaDraws'")]
        {
            .alphaDraws.resize(.alphaStart)
        }
    }
}
