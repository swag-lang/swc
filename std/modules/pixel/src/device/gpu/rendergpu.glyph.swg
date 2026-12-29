#global #[Swag.StrictSafety]

using Core, Core.Math, Core.Math.Simd

enum GpuGlyphMode
{
    None
    Bitmap
    Msdf
}

struct GpuGlyphState
{
    mode:         GpuGlyphMode
    atlas:        GpuTexture
    range:        f32
    effect:       bool
    effectsIndex: u32
}

private func glyphEffectData(params: FontEffectParams)->DeviceShaders.GlyphEffects
{
    let outline = params.outlineColor.toVector4()
    let glow    = params.glowColor.toVector4()
    return {
        outlineColor: [outline.x, outline.y, outline.z, outline.w],
        glowColor: [glow.x, glow.y, glow.z, glow.w],
        faceDilate: params.faceDilate,
        faceSoftness: params.faceSoftness,
        outlineWidth: params.outlineWidth,
        glowOffset: params.glowOffset,
        glowInner: params.glowInner,
        glowOuter: params.glowOuter,
        glowPower: params.glowPower,
        bevel: params.bevel}
}

impl GpuPaintRecording
{
    mtd drawGlyph(renderer: *RenderGpu, glyph: GpuGlyphState, brush: DeviceShaders.BrushPush, blend: Gpu.BlendMode, colorMask: Gpu.ColorWriteMask) fail
        where ends .list
    {
        if not glyph.atlas.handle.isValid()
        {
            fail RenderResourceError{"a glyph draw has no bound atlas"}
        }

        if glyph.mode == .Msdf
        {
            .selectPipeline(try renderer.pipelineFor({.Msdf, blend, colorMask, .surface.format}))
            .list.setPushConstants(DeviceShaders.MsdfPush{
                brush: brush, atlas: glyph.atlas.descriptor.index, gamma: FontGamma, range: glyph.range,
                effects: glyph.effect ? 1 : 0, effectsBuffer: .effectsBuffer, effectsIndex: glyph.effectsIndex})
        }
        else
        {
            let sampler = try renderer.samplerFor({})
            .selectPipeline(try renderer.pipelineFor({.Bitmap, blend, colorMask, .surface.format}))
            .list.setPushConstants(DeviceShaders.BitmapPush{
                brush: brush, atlas: glyph.atlas.descriptor.index, sampler: sampler.index, gamma: FontGamma})
        }
    }

    mtd completeAtlasWrites()
    {
        for atlas in .uploadedAtlases
        {
            atlas.dirty = false
        }

        for cache in .uploadedCaches
        {
            cache.dirty = false
            for atlas in cache.atlases
            {
                if atlas.dirty
                {
                    cache.dirty = true
                    break
                }
            }
        }
    }
}

internal impl RenderGpu
{
    mtd const hasFontAtlas(atlas: *const GlyphAtlas)->bool
    {
        let handle = atlas.texture.handle
        return atlas.texture.generation.tag == .generation.tag and
               atlas.texture.isValid() and
               .textures.contains(cast(u64, handle))
    }

    mtd const glyphUploadBudget(painter: *const Painter)->u64
    {
        var bytes = 0_u64
        for cmd in painter.commandBuffer
        {
            if cmd.op is .SetFontEffect and cmd.fontEffect.enabled != 0
            {
                bytes += #sizeof(DeviceShaders.GlyphEffects)
            }
            else if cmd.op is .UpdateFont
            {
                let cache = cmd.font.fontRef.cache
                for atlas in cache.atlases where atlas.dirty and .hasFontAtlas(atlas)
                {
                    let width  = atlas.dirtyMaxX - atlas.dirtyMinX
                    let height = atlas.dirtyMaxY - atlas.dirtyMinY
                    bytes += cast(u64, width) * height * atlas.bytesPerPixel + 15
                }
            }
        }

        return bytes
    }

    mtd prepareGlyphEffects(painter: *const Painter, table: *GpuPaintTable, record: *GpuPaintRecording) fail
    {
        var effects: Array!{DeviceShaders.GlyphEffects}
        for cmd in painter.commandBuffer where cmd.op is .SetFontEffect and cmd.fontEffect.enabled != 0
        {
            effects.add(glyphEffectData(cmd.fontEffect))
        }

        record.effectsBuffer = (try .uploadTable(table, ref record.list, paintBytes(effects.toSlice()))).index
    }

    mtd updateFont(record: *GpuPaintRecording, cache: *GlyphCache) fail
        where ends record.uploadedCaches
        where ends record.list
        where ends record.uploadedAtlases
        where record.uploadedCaches keeps cache
        where record.uploadedAtlases keeps cache.atlases
    {
        if record.uploadedCaches.contains(cache)
        {
            return
        }

        for ref atlas in cache.atlases where atlas.dirty
        {
            discard try .uploadFontAtlas(record, atlas)
        }

        record.uploadedCaches.add(cache)
    }

    mtd uploadFontAtlas(record: *GpuPaintRecording, atlas: *GlyphAtlas)->GpuTexture fail
        where ends record.uploadedAtlases
        where ends record.list
        where record.uploadedAtlases keeps atlas
    {
        if not .hasFontAtlas(atlas)
        {
            let width  = cast(s32, atlas.width / atlas.bytesPerPixel)
            let height = cast(s32, atlas.height)
            let format = atlas.bytesPerPixel == 1 ? Gpu.TextureFormat.R8 : .Rgba8
            let id     = try .allocateTexture(width, height, atlas.data.toSlice(), false, true, format)
            atlas.texture.attach(cast(TextureHandle, id), atlas.bytesPerPixel == 1 ? .Gray8 : .RGBA8, width, height, .generation)
            let created = try .resolveTexture(atlas.texture)
            if atlas.dirty
            {
                #[Swag.Trusted("The command list comes from the frame ring of the device, and never lives in the storage of this array")]
                {
                    record.uploadedAtlases.add(atlas)
                }
            }

            return created
        }

        let image = try .resolveTexture(atlas.texture)
        if not atlas.dirty or record.uploadedAtlases.contains(atlas)
        {
            return image
        }

        let width  = atlas.dirtyMaxX - atlas.dirtyMinX
        let height = atlas.dirtyMaxY - atlas.dirtyMinY
        let row    = cast(u64, width) * atlas.bytesPerPixel
        let staged = try .uploads.allocate(row * height)
        let source = atlas.data.toSlice()
        let xBytes = cast(u64, atlas.dirtyMinX) * atlas.bytesPerPixel
        for y in height
        {
            let at = (cast(u64, atlas.dirtyMinY) + y) * atlas.width + xBytes
            Slice.copy(staged.bytes[y * row until y * row + row], source[at until at + row])
        }

        record.finishPass()
        record.list.barrier(Gpu.Barrier.ofTexture(image.handle, .ShaderRead, .CopyDest))
        record.list.copyBufferToTextureRegion(staged.buffer, staged.offset, {texture: image.handle}, {atlas.dirtyMinX, atlas.dirtyMinY, width, height})
        record.list.barrier(Gpu.Barrier.ofTexture(image.handle, .CopyDest, .ShaderRead))
        #[Swag.Trusted("The command list comes from the frame ring of the device, and never lives in the storage of this array")]
        {
            record.uploadedAtlases.add(atlas)
        }

        return image
    }
}
