#global internal

using Core, Core.Math

// Exclusive pixel bounds of the transmission area that one copy or downsample writes.
struct TransmissionRegion
{
    left, top:     u32
    right, bottom: u32
}

impl TransmissionRegion
{
    const PaneDepthPixels = 2_u64 * 1024 * 1024

    // Mixed transparency splits the same storage budget between two depth images.
    func paneDepthBudget(mixed: bool)->u64 => mixed ? PaneDepthPixels / 2 : PaneDepthPixels

    func full(width, height: u32)->TransmissionRegion => {right: width, bottom: height}

    mtd const pixelCount()->u64 => .isEmpty() ? 0 : cast(u64, .right - .left) * (.bottom - .top)

    // Keep the 8 by 8 LOD dither aligned with the full-resolution pass.
    mtd const depthCrop(width, height: u32)->TransmissionRegion
    {
        if .isEmpty()
        {
            return {}
        }

        return {.left & ~7_u32, .top & ~7_u32, Math.min((.right + 7) & ~7_u32, width),
                Math.min((.bottom + 7) & ~7_u32, height)}
    }

    mtd const depthOrigin()->u32 => .isEmpty() ? 0 : (.left | (.top << 16)) + 1

    // Returns the region as a shader reads it.
    mtd const lanes()->Shading.U32x4 => [.left, .top, .right, .bottom]

    func projected(low, high: Vector2, width, height: u32)->TransmissionRegion
    {
        let size  = Vector2{cast(f32, width), cast(f32, height)}
        let first = (low * 0.5 + Vector2{0.5, 0.5}) * size
        let last  = (high * 0.5 + Vector2{0.5, 0.5}) * size

        // Pad by a pixel for rasterization rounding, then clamp to the view.
        return {cast(u32, Math.clamp(Math.floor(first.x) - 1, 0, size.x)),
                cast(u32, Math.clamp(Math.floor(first.y) - 1, 0, size.y)),
                cast(u32, Math.clamp(Math.ceil(last.x) + 1, 0, size.x)),
                cast(u32, Math.clamp(Math.ceil(last.y) + 1, 0, size.y))}
    }

    mtd const isEmpty()->bool => .left >= .right or .top >= .bottom

    mtd const united(other: TransmissionRegion)->TransmissionRegion
    {
        if .isEmpty()
        {
            return other
        }

        if other.isEmpty()
        {
            return me
        }

        return {Math.min(.left, other.left), Math.min(.top, other.top),
                Math.max(.right, other.right), Math.max(.bottom, other.bottom)}
    }

    mtd const intersected(other: TransmissionRegion)->TransmissionRegion
        => {Math.max(.left, other.left), Math.max(.top, other.top),
            Math.min(.right, other.right), Math.min(.bottom, other.bottom)}

    mtd const isFull(width, height: u32)->bool => .left == 0 and .top == 0 and .right == width and .bottom == height

    // Every destination box that includes any area of a changed source texel must be rebuilt.
    mtd const downsampled(width, height, nextWidth, nextHeight: u32)->TransmissionRegion
    {
        let left   = cast(s32, cast(u64, .left) * nextWidth / width)
        let top    = cast(s32, cast(u64, .top) * nextHeight / height)
        let right  = cast(u32, (cast(u64, .right) * nextWidth + width - 1) / width)
        let bottom = cast(u32, (cast(u64, .bottom) * nextHeight + height - 1) / height)

        // Include neighbors at the boundary of the filter's floating-point weights.
        return {cast(u32, Math.max(left - 1, 0)), cast(u32, Math.max(top - 1, 0)),
                Math.min(right + 1, nextWidth), Math.min(bottom + 1, nextHeight)}
    }
}

// Copies the scene behind the glass into the mip-chained texture that transmission refracts.
//
// Transmission and volume (`KHR_materials_transmission`, `KHR_materials_volume`) do not blend:
// a transmissive surface reads the light behind it from this copy, at a
// level of detail that grows with its roughness, as the glTF Sample Viewer does. The copy fills
// the samples no surface covers with the background, so glass in front of nothing shows the
// background; then each level is built from the one above by a compute dispatch that averages
// exactly the area each texel covers (`renderer/shaders/downsample.swg`). The copy has the size of the
// view, whose levels are rarely half the size of the one above: the linear blits of
// `generateMipmaps` read a fixed two by two neighborhood and skip texels there, which darkened
// or brightened the coarse levels the roughest surfaces read. Without storage textures the
// device's blits remain. The pass is declared only when the frame has transmissive draws.
struct TransmissionCopyPass
{
    pipeline:   PipelineHandle
    downsample: PipelineHandle     // Builds each level from the one above; none to use blits.
    refresh:    PipelineHandle     // Updates a region of an existing copy through a storage image.
    region:     TransmissionRegion
    sampler:    Descriptor     // Sampler table entry the scene color is read with.
    width:      u32            // Size of the first level of the copy.
    height:     u32
    sceneColor: GraphResource     // Resolved scene color behind the glass.
    copy:       GraphResource     // Mip-chained texture it fills.
    gbuffer:    GraphResource     // Supplies view-texture reactivity for lit history.
    baseLevelOnly: bool        // Lit history for hybrid reflections without a screen-space resolve.
    background: Vector4           // Linear background radiance under the uncovered samples, pre-exposed.
}

impl IRenderPass for TransmissionCopyPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let copy   = graph.texture(.copy)
        var region = TransmissionRegion.full(.width, .height)
        if .refresh.isValid()
        {
            region = .region
            let source      = graph.textureDescriptor(.sceneColor)
            let destination = graph.storageDescriptor(.copy)
            commands.setPipeline(.refresh)
            commands.setPushConstants(Shading.TransmissionRefreshPush{
                source: source.index,
                destination: destination.index,
                sampler: .sampler.index,
                region: region.lanes(),
                background: vectorOf(.background)})
            commands.dispatch((region.right - region.left + 7) / 8, (region.bottom - region.top + 7) / 8)
            commands.barrier({resource: .Texture, texture: copy, before: .ShaderWrite, after: .ShaderWrite, levelCount: 1})
        }
        else
        {
            commands.beginTexturePass({copy}, {})
            commands.setPipeline(.pipeline)
            let source    = ColorSource.of(graph, .sceneColor, .sampler.index)
            var constants = Shading.CopyPush{background: vectorOf(.background), source: source.texture, sampler: source.sampler}
            if .gbuffer.isValid()
            {
                constants.motion = graph.colorDescriptor(.gbuffer, 1).index
            }

            commands.setPushConstants(constants)
            commands.draw(3)
            commands.endPass()
            if .baseLevelOnly
            {
                return
            }

            // The graph knows the full copy as drawn into, which is how the pass leaves it.
            if not .downsample.id
            {
                commands.barrier(Barrier.ofTexture(copy, .ColorTarget, .CopyDest))
                commands.generateMipmaps(copy)
                commands.barrier(Barrier.ofTexture(copy, .CopyDest, .ColorTarget))
                return
            }

            commands.barrier(Barrier.ofTexture(copy, .ColorTarget, .ShaderWrite))
        }

        commands.setPipeline(.downsample)
        let levels = 32 - Math.leadingZeros(Math.max(.width, .height))
        var width  = .width
        var height = .height
        var level  = 1_u32
        while level < levels
        {
            let nextWidth  = Math.max(width >> 1, 1)
            let nextHeight = Math.max(height >> 1, 1)
            region = region.downsampled(width, height, nextWidth, nextHeight)
            let source      = graph.storageDescriptor(.copy, level - 1)
            let destination = graph.storageDescriptor(.copy, level)

            // A whole, aligned tile can produce two further levels locally. Keep
            // cropped updates on the single-level path to preserve their padded borders.
            var constants = Shading.DownsamplePush{source: source.index, destination: destination.index, region: region.lanes()}
            var count     = 1_u32
            if region.left == 0 and
               region.top == 0 and
               region.right == nextWidth and
               region.bottom == nextHeight and
               width % 4 == 0 and
               height % 4 == 0
            {
                constants.second = graph.storageDescriptor(.copy, level + 1).index
                count = 2
                if width % 8 == 0 and height % 8 == 0
                {
                    constants.third = graph.storageDescriptor(.copy, level + 2).index
                    count = 3
                }
            }

            commands.setPushConstants(constants)
            commands.dispatch((region.right - region.left + 7) / 8, (region.bottom - region.top + 7) / 8)
            commands.barrier({resource: .Texture, texture: copy, before: .ShaderWrite, after: .ShaderWrite, level: level, levelCount: count})
            width  = Math.max(width >> count, 1)
            height = Math.max(height >> count, 1)
            if count > 1
            {
                region = TransmissionRegion.full(width, height)
            }

            level += count
        }

        if not .refresh.isValid()
        {
            commands.barrier(Barrier.ofTexture(copy, .ShaderWrite, .ColorTarget))
        }
    }
}

// Fragment selection against the nearest sampled pane depth, shared with forward.swg.
enum PaneClip
{
    AlphaInFront
    AlphaBehind
    RearGlass
    NearestGlass
    AlphaBetween
}

// Draws the blended and transmissive draws over the shaded opaque scene, in the order given.
//
// The sorted path composites back to front by draw center. The alpha capture keeps two exact
// samples per pixel and sends deeper samples to a weighted tail for the resolve.
//
// Surfaces are shaded by the same material functions as the opaque pass, with the same lighting.
// Blended surfaces write premultiplied color and their alpha, test depth and write none, so they
// do not hide each other; transmissive surfaces that do not blend write depth, as opaque ones.
struct TransparentPass
{
    renderer:      *const Renderer
    world:         *const RenderWorld
    frame:         Shading.FrameConstants
    background:    Vector4                 // Linear backdrop already included in the transmission copy.
    keys:          [..] const u64 = []     // A slice of the sorted transparent draws.
    color:         GraphResource           // Scene color it draws into.
    particles:     ParticleDraws
    gpuParticles:  GpuParticleDraws
    transmission:  GraphResource           // Copy of the opaque scene, when a draw refracts.
    opaqueDepth:   GraphResource           // Depth for rejecting foreground samples when the G-buffer exists.
    visibility:    GraphResource           // Near-field visibility of the foremost alpha-blended surfaces.
    reflections:   GraphResource           // Reflections of the foremost transmitting surfaces.
    filteredGlass: GlassReflectionFilter
    refraction:    [2] GraphResource // Sky radiance through smooth, separated glass volumes.
    paneDepth:     GraphResource     // Nearest transmissive depth for clipping alpha or glass layers.
    rearDepth:     GraphResource     // Second pane depth when alpha is split around both panes.
    paneClip:      PaneClip
    clipRegion:    TransmissionRegion     // Bounds for a cropped alpha interval between panes.
    capture:       AlphaResources
    unclipped:     [..] const u64 = []     // Draws wholly behind the panes fill the entire transmission source.
    fog:           GraphResource           // Integrated volumetric fog, which blended surfaces apply at their depth.
}

impl TransparentPass
{
    // Returns the items of the pass: its draws, which split into parts that keep their order.
    mtd const itemCount()->u32 => cast(u32, .keys.count)
}

impl IRenderPass for TransparentPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
    {
        let renderer = .renderer
        var frame    = ForwardPass.shadingRecord(renderer, .frame)
        if .visibility.isValid()
        {
            frame.indirectOcclusion[0] = graph.textureDescriptor(.visibility).index
            frame.indirectOcclusion[1] = renderer.defaultEntry.index
        }

        if .reflections.isValid()
        {
            frame.glassTextures[0] = graph.textureDescriptor(.reflections).index
        }

        if .filteredGlass.color.isValid()
        {
            frame.transparentLayers[2] = graph.textureDescriptor(.filteredGlass.color).index
            frame.transparentLayers[3] = graph.textureDescriptor(.filteredGlass.depth).index
            frame.screenTextures[3]    = renderer.screenSpace.linear.index
        }

        for output, index in .refraction where output.isValid()
        {
            frame.glassExit[index] = graph.textureDescriptor(output).index
        }

        if .opaqueDepth.isValid() or .paneDepth.isValid() or .particles.depth.isValid()
        {
            frame.transmissionDepth[1] = .opaqueDepth.isValid() ? renderer.screenSpace.nearest.index : renderer.defaultEntry.index
        }

        if .opaqueDepth.isValid()
        {
            frame.transmissionDepth[0] = graph.depthDescriptor(.opaqueDepth).index
        }

        if .paneDepth.isValid()
        {
            frame.transmissionDepth[2] = graph.textureDescriptor(.paneDepth).index
            frame.transmissionDepth[3] = cast(u32, .paneClip)
        }

        if .rearDepth.isValid()
        {
            frame.transparentLayers[1] = graph.textureDescriptor(.rearDepth).index
        }

        if .fog.isValid()
        {
            frame.fogVolume[0] = graph.textureDescriptor(.fog).index
        }

        let target = graph.target(.color)
        if .capture.layers.isValid()
        {
            frame.transparentLayers[0] = graph.bufferDescriptor(.capture.layers).index
            let views: [2] TextureView = [{graph.texture(.capture.weights)}, {graph.texture(.capture.opticalDepth)}]
            commands.beginTexturePass(views, {}, target)
        }
        else
        {
            commands.resumePass(target)
        }

        if not .clipRegion.isEmpty()
        {
            commands.setScissor({.clipRegion.left, .clipRegion.top, .clipRegion.right - .clipRegion.left, .clipRegion.bottom - .clipRegion.top})
        }

        if .transmission.isValid()
        {
            func unorm16(value: f32)->u32 => cast(u32, Math.round(Math.clamp(value, 0.0, 1.0) * 65535))
            frame.transmissionSource = [graph.textureDescriptor(.transmission).index, renderer.clampEntry.index,
                                        unorm16(.background.x) | (unorm16(.background.y) << 16), unorm16(.background.z)]
        }

        let record = graph.writeRecord(commands, frame)
        let keys   = (.capture.layers.isValid() or .particles.keys.count) ? .keys : .keys[items.first until items.first + items.count]
        if not .particles.keys.count
        {
            recordDraws(renderer, .world, keys, .Transparent, commands, record)
        }
        else
        {
            var push = renderer.recordedDraws.constants
            push.frame     = record
            push.drawTable = .particles.entry
            push.material  = .particles.depth.isValid() ? graph.depthDescriptor(.particles.depth).index : 0

            // Particle vertices use these forward fields for the pane mask and its requested bit.
            push.visibilityDraw = .particles.paneMasks.isValid() ? graph.bufferDescriptor(.particles.paneMasks).index : 0
            push.draw = 1_u32 << cast(u32, .paneClip)
            let count = .particles.keys.count
            if .capture.layers.isValid()
            {
                recordDraws(renderer, .world, keys, .Transparent, commands, record)
                .particles.record(commands, push, 0, count)
            }
            else
            {
                // Both lists use the same descending view-depth key. Batch consecutive sprites
                // until a scene draw must be composed between them.
                var firstSprite, firstDraw: u64
                for key, draw in keys
                {
                    var end = firstSprite
                    while end < count and (.particles.keys[end] >> 32) < (key >> 32)
                    {
                        end += 1
                    }

                    if end == firstSprite
                    {
                        continue
                    }

                    recordDraws(renderer, .world, keys[firstDraw until draw], .Transparent, commands, record)
                    .particles.record(commands, push, firstSprite, end)
                    firstSprite = end
                    firstDraw   = draw
                }

                recordDraws(renderer, .world, keys[firstDraw until], .Transparent, commands, record)
                if firstSprite < count
                {
                    .particles.record(commands, push, firstSprite, count)
                }
            }
        }
        if .gpuParticles.isValid()
        {
            var push = renderer.recordedDraws.constants
            push.frame          = record
            push.drawTable      = graph.bufferDescriptor(.gpuParticles.records).index
            push.material       = .particles.depth.isValid() ? graph.depthDescriptor(.particles.depth).index : 0
            push.visibilityDraw = 0
            commands.setPipeline(.particles.pipeline)
            commands.setPushConstants(push)
            commands.drawIndirect(graph.buffer(.gpuParticles.arguments), 0, 1)
        }

        if .unclipped.count
        {
            frame.transmissionDepth[2] = 0
            recordDraws(renderer, .world, .unclipped, .Transparent, commands, graph.writeRecord(commands, frame))
        }

        commands.endPass()
    }
}

// Rasterizes pane coverage with the same vertex transforms and alpha mask as the lit pass.
struct TransmissionDepthPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    frame:    Shading.FrameConstants
    keys:     [..] const u64 = []
    depth:    GraphResource
    nearest:  GraphResource     // Read when peeling the next pane behind this depth.
    crop:     TransmissionRegion
}

impl IRenderPass for TransmissionDepthPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginDepthPass({graph.texture(.depth)})
        var frame = .frame
        if not .crop.isEmpty()
        {
            let width  = cast(f32, .crop.right - .crop.left)
            let height = cast(f32, .crop.bottom - .crop.top)
            var tile   = Matrix4x4.createScale({frame.viewport.x / width, frame.viewport.y / height, 1})
            tile.m[3, 0] = (frame.viewport.x - 2 * cast(f32, .crop.left)) / width - 1
            tile.m[3, 1] = (frame.viewport.y - 2 * cast(f32, .crop.top)) / height - 1
            frame.viewProjection = columnsOf(matrixOf(frame.viewProjection).multiplied(tile))
        }

        if .nearest.isValid()
        {
            frame.transmissionDepth[1] = .renderer.defaultEntry.index
            frame.transmissionDepth[2] = graph.textureDescriptor(.nearest).index
        }

        recordDraws(.renderer, .world, .keys, .TransmissionDepth, commands, graph.writeRecord(commands, frame))
        commands.endPass()
    }
}
