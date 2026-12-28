using Core, Core.Math, Core.Math.Simd

struct GpuPaintTarget
{
    surface:    GpuTexture
    mask:       GpuTexture
    paintAlpha: bool
    alphaStart: u64
}

struct GpuPaintDraw
{
    brush:        DeviceShaders.BrushPush
    filter:       GpuLayerFilter
    glyph:        GpuGlyphState
    video:        DeviceShaders.YuvSampling
    planar:       bool
    texel:        F32x2
    clip:         Gpu.PassRegion
    first, count: u32
    full:         bool
    bottomUp:     bool
}

struct GpuPaintRecording
{
    list:            Gpu.CommandList
    surface:         GpuTexture
    parents:         Array!{GpuPaintTarget}
    clipMask:        GpuTexture
    maskParent:      GpuTexture
    maskBlend:       Gpu.BlendMode
    maskWriting:     bool
    overlap:         bool
    zeroStrokeAlpha: Gpu.PassRegion
    source:          DeviceShaders.BrushSource
    gradientBuffer:  u32
    atlasBuffer:     u32
    nextGradient:    u32
    nextAtlas:       u32
    brushIndex:      u32
    world:           Transform2
    model:           Transform2
    brush:           BrushBinding
    scale:           f32
    clip:            Math.Rectangle
    clipOn:          bool
    blend:           BlendingMode
    mask:            Gpu.ColorWriteMask
    passOpen:        bool
    pendingColorTarget: Gpu.TextureHandle
    simple:          bool
    scissor:         Gpu.PassRegion
    glyph:           GpuGlyphState
    effectsBuffer:   u32
    filter:          GpuLayerFilter
    paintAlpha:      bool
    alphaStart:      u64
    hatchTile:       [2] u32
    alphaDraws:      Array!{GpuPaintDraw}
    nextEffect:      u32
    uploadedAtlases: Array!{*GlyphAtlas}
    uploadedCaches:  Array!{*GlyphCache}
    scissorSet:      bool
    bound:           Gpu.PipelineHandle
}

impl GpuPaintRecording
{
    mtd bindBrush(brush: BrushBinding)
    {
        .brush  = brush
        .source = brushSource(brush)
        switch .source
        {
        case .Linear, .Radial, .Sweep:
            .brushIndex   = .nextGradient
            .nextGradient += 1

        case .AtlasRect:
            .brushIndex = .nextAtlas
            .nextAtlas  += 1

        case .Hatch:
            .hatchTile = Hatch.packedTile(brush.hatch)

        default:
            break
        }
    }

    mtd setMaskMode(mode: ClippingMode)
    {
        .maskBlend = mode == .Set ? .Maximum : .DestinationOut
    }

    mtd startMask(renderer: *RenderGpu, mode: ClippingMode) fail
    {
        if .maskWriting
        {
            fail RenderResourceError{"a clipping region is already being written"}
        }

        .maskParent = .surface
        let image = try renderer.maskFor(.surface.width, .surface.height, .parents.count, .paintAlpha)
        .switchSurface(image)
        .maskWriting = true
        .setMaskMode(mode)
        .prepareColorTarget()
        .list.beginTexturePass({texture: image.handle}, {})
        .passOpen = true
    }

    mtd endMask() fail
    {
        if not .maskWriting
        {
            fail RenderResourceError{"no clipping region is being written"}
        }

        .clipMask = .surface
        .switchSurface(.maskParent)
        .maskParent  = {}
        .maskWriting = false
    }

    mtd setClip(rect: Math.Rectangle)
    {
        let left   = Math.round(rect.x * .scale)
        let top    = Math.round(rect.y * .scale)
        let right  = Math.round(rect.right() * .scale)
        let bottom = Math.round(rect.bottom() * .scale)
        .clip   = {left, top, right - left, bottom - top}
        .clipOn = true
    }

    mtd const clipRegion()->Gpu.PassRegion
    {
        let full = Math.Rectangle{0, 0, cast(f32, .surface.width), cast(f32, .surface.height)}
        let rect = .clipOn ? Math.Rectangle.intersect(full, .clip) : full
        if rect.isEmpty()
        {
            return {}
        }

        return {cast(u32, rect.x), cast(u32, rect.y), cast(u32, rect.width), cast(u32, rect.height)}
    }

    mtd const pathTransform()->Transform2
    {
        var transform = .world
        transform.multiply(.model)
        return transform
    }

    mtd const geometry()->DeviceShaders.GeometryTransform
    {
        let transform  = .pathTransform()
        let horizontal = 2 * .scale / cast(f32, .surface.width)
        let vertical   = 2 * .scale / cast(f32, .surface.height)
        return {
            axisX: [transform.m11 * horizontal, transform.m12 * vertical],
            axisY: [transform.m21 * horizontal, transform.m22 * vertical],
            offset: [transform.m31 * horizontal - 1, transform.m32 * vertical - 1]}
    }

    mtd const mapping(bottomUp: bool)->DeviceShaders.TextureMapping
    {
        let bounds        = .brush.boundRect
        let min:    F32x2 = [bounds.x, bounds.y]
        let extent: F32x2 = .brush.uvMode == .Tile ?
                            [.brush.textureRect.z, .brush.textureRect.w] : [bounds.z - bounds.x, bounds.w - bounds.y]
        const Minimum: F32x2 = [1e-6, 1e-6]
        var scale  = 1 / Swag.max(extent, Minimum)
        var offset = -min * scale
        if bottomUp
        {
            scale.y  = -scale.y
            offset.y = 1 - offset.y
        }

        return {scale, offset}
    }

    mtd enterPass()
    {
        if .passOpen
        {
            return
        }

        .prepareColorTarget()
        .list.resumeTexturePass({texture: .surface.handle})
        .passOpen = true
    }

    private mtd prepareColorTarget()
    {
        let target = .surface.handle
        if .pendingColorTarget == target
        {
            // The previous pass wrote this texture. Keep its layout and order the color writes.
            .list.barrier(Gpu.Barrier.ofTexture(target, .ColorTarget, .ColorTarget))
            .pendingColorTarget = {}
            return
        }

        .publishColorTarget()
        .list.barrier(Gpu.Barrier.ofTexture(target, .ShaderRead, .ColorTarget))
    }

    private mtd publishColorTarget()
    {
        if .pendingColorTarget.isValid()
        {
            .list.barrier(Gpu.Barrier.ofTexture(.pendingColorTarget, .ColorTarget, .ShaderRead))
            .pendingColorTarget = {}
        }
    }

    private mtd endColorPass()
    {
        if not .passOpen
        {
            return
        }

        .list.endPass()
        .pendingColorTarget = .surface.handle
        .passOpen           = false
        .scissorSet         = false
        .bound              = {}
        .zeroStrokeAlpha    = {}
    }

    mtd finishPass()
    {
        .endColorPass()
        .publishColorTarget()
    }

    mtd switchSurface(surface: GpuTexture)
    {
        .endColorPass()
        .surface = surface
    }

    mtd selectPipeline(pipeline: Gpu.PipelineHandle)
    {
        if .bound != pipeline
        {
            .list.setPipeline(pipeline)
            .bound = pipeline
        }
    }

    mtd setScissor(clip: Gpu.PassRegion)
    {
        if not .scissorSet or
           .scissor.x != clip.x or
           .scissor.y != clip.y or
           .scissor.width != clip.width or
           .scissor.height != clip.height
        {
            .list.setScissor(clip)
            .scissor    = clip
            .scissorSet = true
        }
    }

    mtd clear(renderer: *RenderGpu, color: Color) fail
    {
        let clip = .clipRegion()
        if not clip.width or not clip.height or .mask == .None
        {
            return
        }

        if .mask.has(.Alpha)
        {
            .zeroStrokeAlpha = {}
        }

        if .mask == .All and not .clipOn
        {
            .endColorPass()
            .prepareColorTarget()
            .list.beginTexturePass({texture: .surface.handle}, color.toVector4())
            .passOpen = true
            return
        }

        .enterPass()
        .setScissor(clip)
        .selectPipeline(try renderer.pipelineFor({.Clear, .Opaque, .mask, .surface.format}))
        let rgba = color.toVector4()
        .list.setPushConstants(DeviceShaders.ClearPush{color: [rgba.x, rgba.y, rgba.z, rgba.w]})
        .list.draw(3)
    }

    mtd drawBatch(renderer: *RenderGpu, painter: *const Painter, batch: TriangleBatch) fail
    {
        let clip   = .clipRegion()
        let mask   = .maskWriting ? Gpu.ColorWriteMask.Red : .mask
        let replay = .paintAlpha and not .maskWriting
        if not batch.count or not clip.width or not clip.height or (mask == .None and not replay)
        {
            return
        }

        if cast(u64, batch.start) + batch.count > painter.vertexBuffer.count or batch.count % 3
        {
            fail RenderResourceError{"painter triangle range is invalid"}
        }

        let fixed = .maskWriting ? {mode: .maskBlend, programmable: false} : fixedGpuBlend(.blend)
        let blend = fixed.mode
        var draw  = GpuPaintDraw{
            filter: .filter, glyph: .glyph, clip: clip, first: batch.start, count: batch.count,
            full: .simple or batch.fullCoverageRect or batch.fullCoverageTexture,
            brush: {
                transform: .geometry(),
                source: .source,
                mask: .clipMask.descriptor.index,
                maskMode: .maskWriting ? .Write : .clipMask.handle.isValid() ? .Cut : .None,
                output: not .maskWriting and blend == .Opaque ? .Copy : .Straight,
                dataBuffer: .source == .AtlasRect ? .atlasBuffer : .gradientBuffer,
                dataIndex: .brushIndex}}
        if .source == .Texture or .source == .AtlasRect
        {
            let image = try renderer.resolveTexture(.brush.texture)
            if image.handle == .surface.handle
            {
                fail RenderResourceError{"a texture cannot be sampled while it is a color target"}
            }

            let sampler = try renderer.samplerFor(.brush)
            draw.brush.texture = image.descriptor.index
            draw.brush.sampler = sampler.index
            draw.brush.mapping = draw.filter.kind == .None ? .mapping(image.bottomUp and .source != .AtlasRect) : .filterMapping(image.bottomUp and draw.filter.kind != .Resolve)
            draw.texel         = [1_f32 / image.width, 1_f32 / image.height]
            draw.bottomUp      = image.bottomUp
            if let video = renderer.yuvTextures.tryFind(cast(u64, .brush.texture.handle))
            {
                var chroma = .brush
                chroma.interpolationMode = .Linear
                let chromaSampler = try renderer.samplerFor(chroma)
                draw.planar        = true
                draw.video         = video.value.sampling(chromaSampler.index)
                draw.brush.mapping = .filterMapping(false)
            }

            if image.format == .Bc4
            {
                draw.brush.source = .source == .AtlasRect ? .GrayAtlasRect : .GrayTexture
            }
        }
        else if .source == .Hatch
        {
            draw.brush.dataBuffer = .hatchTile[0]
            draw.brush.dataIndex  = .hatchTile[1]
            draw.brush.mapping    = {[1, 1], [-.brush.boundRect.x, -.brush.boundRect.y]}
        }

        if .overlap and not .maskWriting
        {
            draw.brush.output = .Straight
            draw.clip         = .batchScissor(clip, batch)
            if draw.clip.width and draw.clip.height
            {
                let reusable = .source == .Solid and .filter.kind == .None and .glyph.mode == .None and not replay
                try .drawStroke(renderer, ref draw, reusable)
            }
        }
        else if mask != .None
        {
            if mask.has(.Alpha)
            {
                .zeroStrokeAlpha = {}
            }

            if not fixed.programmable
            {
                try .emitDraw(renderer, ref draw, blend, mask)
            }
            else
            {
                try .drawComposite(renderer, painter, batch, ref draw, mask)
            }
        }

        if replay
        {
            draw.brush.output = .Straight
            .alphaDraws.add(draw)
        }
    }

    mtd emitDraw(renderer: *RenderGpu, draw: *const GpuPaintDraw, blend: Gpu.BlendMode, mask: Gpu.ColorWriteMask) fail
    {
        .enterPass()
        .setScissor(draw.clip)
        let push  = draw.brush
        let glyph = draw.glyph
        // Text decorations draw with full coverage between the font command and the atlas binding.
        let full = draw.full or glyph.mode != .None
        if glyph.mode != .None and glyph.atlas.handle.isValid()
        {
            try .drawGlyph(renderer, glyph, push, blend, mask)
        }
        else if draw.planar
        {
            .selectPipeline(try renderer.pipelineFor({full ? .Yuv : .YuvCoverage, blend, mask, .surface.format}))
            .list.setPushConstants(DeviceShaders.YuvPush{push, draw.video})
        }
        else if draw.filter.kind != .None
        {
            try .drawFilter(renderer, draw, blend, mask)
        }
        else if full and push.maskMode == .None and push.source == .Solid
        {
            .selectPipeline(try renderer.pipelineFor({.Solid, blend, mask, .surface.format}))
            .list.setPushConstants(push.transform)
        }
        else if full and push.maskMode == .None and push.source == .Texture
        {
            .selectPipeline(try renderer.pipelineFor({.Rgba, blend, mask, .surface.format}))
            .list.setPushConstants(DeviceShaders.RgbaPush{
                transform: push.transform, mapping: push.mapping, texture: push.texture, sampler: push.sampler})
        }
        else
        {
            .selectPipeline(try renderer.pipelineFor({full ? .Brush : .Coverage, blend, mask, .surface.format}))
            .list.setPushConstants(push)
        }

        .list.draw(draw.count, draw.first)
    }
}

private func gpuColorMask(mask: ColorMask)->Gpu.ColorWriteMask
{
    var flags = Gpu.ColorWriteMask.None
    if mask.r
    {
        flags |= .Red
    }

    if mask.g
    {
        flags |= .Green
    }

    if mask.b
    {
        flags |= .Blue
    }

    if mask.a
    {
        flags |= .Alpha
    }

    return flags
}

private func fixedGpuBlend(mode: BlendingMode)->struct {mode: Gpu.BlendMode, programmable: bool}
{
    switch mode
    {
    case .Copy:          return {.Opaque, false}
    case .Alpha:         return {.StraightAlpha, false}
    case .Premultiplied: return {.Alpha, false}
    case .Add:           return {.Additive, false}
    case .Max:           return {.Maximum, false}
    default:             return {.StraightAlpha, true}
    }
}

internal impl RenderGpu
{
    mtd releasePainterTemps(painter: *Painter)
    {
        for cmd in painter.commandBuffer
        {
            if cmd.op is .ReleaseTexture
            {
                .destroyTexture(cmd.texture0.texture, false)
            }
            else if cmd.op is .ReleaseRenderTarget
            {
                .returnPooledTarget(cmd.renderTgt.tgt)
            }
        }

        painter.markSubmitted()
    }

    mtd drawPainter(painter: *Painter) fail
    {
        defer
        {
            .releasePainterTemps(painter)
            .retireMasks()
            .retireBlendScratch()
        }

        let device   = unwrap .device
        let slot     = try .frames.begin(device)
        let target   = .targetTexture()
        let targetId = cast(u64, target.handle)
        var record   = GpuPaintRecording{
            surface: try .resolveTexture(target),
            world: .world, scale: painter.contentScale(), clip: .scissor, clipOn: .scissorOn,
            blend: .Alpha, mask: .Red | .Green | .Blue}
        record.model.setIdentity()
        if let clip = .targetClips.tryFind(targetId)
        {
            record.restoreClip(clip.value)
        }

        try .preparePaintData(painter, ref record, slot)

        for cmd in painter.commandBuffer
        {
            switch cmd.op
            {
            case .Clear:
                try record.clear(me, cmd.clear.color)

            case .ColorMask:
                record.mask = gpuColorMask(cmd.colorMask)

            case .Transform:
                record.model = cmd.transform.tr

            case .DrawTriangles:
                try record.drawBatch(me, painter, cmd.drawTriangles)

            case .BindTexture0:
                record.bindBrush(cmd.texture0)

            case .ResetTexture0:
                record.bindBrush({})

            case .SetClippingRect:
                record.setClip(cmd.clippingRect.rect)

            case .ResetClippingRect:
                record.clipOn = false

            case .StartClippingRegion:
                try record.startMask(me, cmd.clippingRegion.mode)

            case .SetClippingRegionMode:
                record.setMaskMode(cmd.clippingRegion.mode)

            case .EndClippingRegion:
                try record.endMask()

            case .ResetClippingRegion:
                record.resetMask()

            case .StartNoOverlap:
                record.overlap = true

            case .StopNoOverlap:
                record.overlap = false

            case .SetBlendingMode:
                record.blend = cmd.blendingMode.mode

            case .SetDefaultShader:
                let shader = cmd.defaultShader
                record.simple = shader.id == .Simple
                record.filter = {}
                switch shader.id
                {
                case .Default, .Simple: break
                case .Blur:    record.filter = {kind: .Blur, vertical: shader.axis != 0, radius: shader.radius * record.scale}
                case .Resolve: record.filter = {kind: .Resolve, factor: shader.factor}
                }

            case .SetBackdropShader:
                record.filter = {kind: .Backdrop, backdrop: cmd.backdropPass}

            case .CaptureBackdrop:
                let capture = ref cmd.backdropCapture
                try record.captureBackdrop(me, try .resolveTexture(capture.tgt.colorBuffer), capture.rect)

            case .BindRenderTarget:
                if record.maskWriting
                {
                    fail RenderResourceError{"a render target cannot be bound while writing a clipping region"}
                }

                record.parents.add({record.surface, record.clipMask, record.paintAlpha, record.alphaStart})
                record.switchSurface(try .resolveTexture(cmd.renderTgt.tgt.colorBuffer))
                record.clipMask   = {}
                record.paintAlpha = cmd.renderTgt.paintAlpha
                record.alphaStart = record.alphaDraws.count

            case .UnbindRenderTarget:
                if not record.parents.count
                {
                    fail RenderResourceError{"painter target stack is empty"}
                }

                if record.maskWriting
                {
                    fail RenderResourceError{"a render target cannot be unbound while writing a clipping region"}
                }

                if record.paintAlpha
                {
                    try record.replayAlpha(me)
                }

                let parent = record.parents.popBack()
                record.switchSurface(parent.surface)
                record.clipMask   = parent.mask
                record.paintAlpha = parent.paintAlpha
                record.alphaStart = parent.alphaStart

            case .StartFont:
                record.glyph.mode = .Bitmap

            case .StartMsdfFont:
                record.glyph.mode = .Msdf

            case .EndFont:
                record.glyph.mode = .None

            case .SetFontEffect:
                record.glyph.effect = cmd.fontEffect.enabled != 0
                if record.glyph.effect
                {
                    record.glyph.effectsIndex = record.nextEffect
                    record.nextEffect         += 1
                }

            case .UpdateFont:
                try .updateFont(ref record, cmd.font.fontRef.cache)

            case .BindTextureFont:
                let params = ref cmd.textureFont
                let cache  = params.font.cache
                if params.atlasIndex < 0 or cast(u64, params.atlasIndex) >= cache.atlases.count
                {
                    fail RenderResourceError{"glyph atlas index is invalid"}
                }

                record.glyph.atlas = try .uploadFontAtlas(ref record, ref cache.atlases[params.atlasIndex])
                record.glyph.range = cast(f32, 2 * cache.spread)

            case .ResetTextureFont:
                record.glyph.atlas = {}

            case .ReleaseTexture, .ReleaseRenderTarget:
                break

            default:
                fail RenderResourceError{"this renderer draft cannot draw the painter command"}
            }
        }

        if record.parents.count
        {
            fail RenderResourceError{"painter targets were left bound"}
        }

        record.finishPass()
        if not record.list.isEmpty()
        {
            try .uploads.flush()
            let ticket = try device.submit({lists: [ref record.list]})
            .frames.track(ticket)
            record.completeAtlasWrites()
        }

        .saveTargetClip(targetId, record.savedClip())
    }
}
