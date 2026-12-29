#global public

using Core, Core.Math

internal impl Renderer
{
    // Keep sorted draws until every capture pipeline is ready for this view.
    mtd prepareAlphaCapture(keys: [..] const u64, required = false)->bool fail
        where ends .alphaCaptures
    {
        .alphaCaptures.clear()
        defer .alphaCaptures.clear()
        if not keys.count
        {
            return false
        }

        .alphaCaptures.reserve(keys.count)
        var ready = true
        catch
        {
            for key in keys
            {
                let index   = key & DrawIndexMask
                let shader  = .pipelines.key(.drawPipelines[index].shading)
                let gpu     = ref .primitives[.drawItems[index].primitive]
                let capture = try .pipelineFor(gpu, .AlphaCapture, shader.has(ShaderKey.MirroredBit), shader.has(ShaderKey.DeformedBit), shader.has(ShaderKey.LevelFadeBit))
                .alphaCaptures.add(capture)
            }

            for capture in .alphaCaptures
            {
                if not try .compositionPipelineReady(capture, required)
                {
                    ready = false
                }
            }
        } as error
        {
            if not required and error is ShaderCompilationError
            {
                if .device is Gpu.IPipelinePreparation as preparation where not preparation.canCookStage()
                {
                    return false
                }
            }

            fail error
        }

        if not ready
        {
            return false
        }

        for key, index in keys
        {
            .drawPipelines[key & DrawIndexMask].shading = .alphaCaptures[index]
        }

        return true
    }

    // Checks the glass that the view can draw before any view in its batch submits.
    mtd const validateGpuParticlePanes(items: [..] const DrawItem, sampledDepth: bool) fail
    {
        for item in items where item.primitive < .primitives.count
        {
            let primitive = ref .primitives[item.primitive]
            let shader    = ShaderKey{primitive.key}
            if primitive.indexCount and (shader.features() & .Transmission) and (not sampledDepth or not canWritePaneDepth(shader))
            {
                fail Errors.BadParameterError{"the view cannot compose GPU particles with its transparent surfaces"}
            }
        }
    }

    private func canWritePaneDepth(shader: ShaderKey)->bool => shader.alphaMode() != .Blend

    // Keep each group's existing order. A blended transmissive surface cannot define the
    // depth of a pane because it leaves a share of the layers behind it visible.
    mtd const partitionTransmission(keys: [..] const u64, panes, blends: *Array!{u64})->bool
        where ends blends
        where ends panes
    {
        for key in keys
        {
            let state  = .drawPipelines[key & DrawIndexMask]
            let shader = .pipelines.key(state.shading)
            if not (shader.features() & .Transmission)
            {
                blends.add(key)
                continue
            }

            if not canWritePaneDepth(shader)
            {
                return false
            }

            panes.add(key)
        }

        return not panes.isEmpty()
    }

    // A pending depth variant must never hide the pane's lit draw.
    mtd preparePaneDepth(panes: [..] const u64, required = false)->bool fail
    {
        for key in panes
        {
            let index  = key & DrawIndexMask
            let state  = ref .drawPipelines[index]
            let shader = .pipelines.key(state.shading)
            let gpu    = ref .primitives[.drawItems[index].primitive]
            state.depth = try .pipelineFor(gpu, .TransmissionDepth, shader.has(ShaderKey.MirroredBit), shader.has(ShaderKey.DeformedBit), shader.has(ShaderKey.LevelFadeBit))
        }

        var ready = true
        for key in panes
        {
            if not try .compositionPipelineReady(.drawPipelines[key & DrawIndexMask].depth, required)
            {
                ready = false
            }
        }

        return ready
    }

    // GPU particles require their pane depth and alpha capture variants in this frame.
    private mtd compositionPipelineReady(index: u32, required: bool)->bool fail
    {
        if let device = .deferredPipelines where required and index != PipelineCache.Missing
        {
            try device.waitForMaterialPipeline(.pipelines.handle(index))
            return true
        }

        return try .materialPipelineReady(index, ref .pipelines)
    }

    // The visibility grid is read only by lit alpha-blended draws. Bound their footprint so
    // rays are not needed over empty tiles, leaving the full view for uncertain bounds.
    mtd const blendVisibilityRegion(world: *const RenderWorld, viewProjection: Matrix4x4, width, height: u32)->TransmissionRegion
    {
        var low  = Vector2{1, 1}
        var high = Vector2{-1, -1}
        for key in .transparentKeys
        {
            let index     = key & DrawIndexMask
            let item      = .drawItems[index]
            let primitive = ref .primitives[item.primitive]
            let shader    = ShaderKey{.materials[primitive.material].key}
            if shader.alphaMode() != .Blend or shader.features() & .Unlit
            {
                continue
            }

            let state = .drawPipelines[index]
            let box   = state.level == NoLevel ? primitive.drawBounds : .meshLevels[state.level].drawBounds
            if .transparentKeys.count > 64 or
               box.isEmpty() or
               .pipelines.key(state.shading).has(ShaderKey.DeformedBit)
            {
                return TransmissionRegion.full(width, height)
            }

            let bounds = OccludedDrawBounds.of(box, world.transforms[item.instance], viewProjection)
            if bounds.nearest <= 0
            {
                return TransmissionRegion.full(width, height)
            }

            low  = {Math.min(low.x, bounds.low.x), Math.min(low.y, bounds.low.y)}
            high = {Math.max(high.x, bounds.high.x), Math.max(high.y, bounds.high.y)}
            if low.x <= -1 and low.y <= -1 and high.x >= 1 and high.y >= 1
            {
                return TransmissionRegion.full(width, height)
            }
        }

        if low.x > high.x or low.y > high.y
        {
            return {}
        }

        return TransmissionRegion.projected(low, high, width, height)
    }

    // Separated pane bounds need only one shading pass. Compare the projected draw bounds
    // directly for small groups, and use conservative grid occupancy for many panes.
    mtd const paneOverlap(world: *const RenderWorld, panes, blends: [..] const u64, viewProjection: Matrix4x4, width, height: u32, particles = 0_u64)->TransmissionRegion
    {
        // Keep pane depth storage within 8 MiB. Mixed views have two depth images and a
        // geometry budget for both the rear pane and the alpha that needs another capture.
        let mixed      = blends.count != 0 or particles != 0
        let maxPixels  = mixed ? TransmissionRegion.PaneDepthPixels / 2 : TransmissionRegion.PaneDepthPixels
        let maxIndices = (mixed ? 64_u64 : 32_u64) * 1024 * 3
        let full       = cast(u64, width) * height <= maxPixels
        if panes.count < 2 or (not full and (mixed or width > 65535 or height > 65535 or panes.count > 64))
        {
            return {}
        }

        var indices = particles * 6
        for group in [panes, blends]
        {
            for key in group
            {
                let index = key & DrawIndexMask
                let level = .drawPipelines[index].level
                let gpu   = ref .primitives[.drawItems[index].primitive]
                indices += level == NoLevel ? gpu.indexCount : .meshLevels[level].indexCount
                if indices > maxIndices
                {
                    return {}
                }
            }
        }

        var projected: [64] OccludedDrawBounds
        let compareBounds = panes.count <= projected.count
        var regionLow     = Vector2{1, 1}
        var regionHigh    = Vector2{-1, -1}
        var overlaps      = false
        var occupied:  [16] u32
        for key, index in panes
        {
            let item  = .drawItems[key & DrawIndexMask]
            let state = .drawPipelines[key & DrawIndexMask]
            let gpu   = ref .primitives[item.primitive]
            let box   = state.level == NoLevel ? gpu.drawBounds : .meshLevels[state.level].drawBounds
            if box.isEmpty() or .pipelines.key(state.shading).has(ShaderKey.DeformedBit)
            {
                return full ? TransmissionRegion.full(width, height) : {}
            }

            let bounds = OccludedDrawBounds.of(box, world.transforms[item.instance], viewProjection)
            if bounds.nearest <= 0
            {
                return full ? TransmissionRegion.full(width, height) : {}
            }

            if compareBounds
            {
                if not overlaps
                {
                    for other in projected[0 until index]
                    {
                        if bounds.low.x <= other.high.x and
                           other.low.x <= bounds.high.x and
                           bounds.low.y <= other.high.y and
                           other.low.y <= bounds.high.y
                        {
                            overlaps = true
                            break
                        }
                    }

                    projected[index] = bounds
                }

                // A draw can overlap itself, so include its whole footprint in the refresh.
                regionLow  = {Math.min(regionLow.x, bounds.low.x), Math.min(regionLow.y, bounds.low.y)}
                regionHigh = {Math.max(regionHigh.x, bounds.high.x), Math.max(regionHigh.y, bounds.high.y)}
                continue
            }

            let low    = bounds.low * 8 + Vector2{8, 8}
            let high   = bounds.high * 8 + Vector2{8, 8}
            let left   = cast(u32, Math.clamp(low.x, 0, 15))
            let right  = cast(u32, Math.clamp(high.x, 0, 15))
            let top    = cast(u32, Math.clamp(low.y, 0, 15))
            let bottom = cast(u32, Math.clamp(high.y, 0, 15))
            let mask   = ((1_u32 << (right - left + 1)) - 1) << left
            for row in top to bottom
            {
                if occupied[row] & mask
                {
                    return TransmissionRegion.full(width, height)
                }

                occupied[row] |= mask
            }
        }

        let overlap = overlaps ? TransmissionRegion.projected(regionLow, regionHigh, width, height) : TransmissionRegion{}
        return full or overlap.depthCrop(width, height).pixelCount() <= maxPixels ? overlap : {}
    }

    // Bounds the full-resolution ray work before dispatch. Large or near-plane-crossing volumes
    // keep the layered screen result.
    mtd const glassRefractionRegions(world: *const RenderWorld, viewProjection: Matrix4x4, width, height: u32)
        ->struct {regions: [2] TransmissionRegion, nearest: f32}
    {
        if width > 65535 or height > 65535
        {
            return {regions: [TransmissionRegion{}, {}], nearest: 0}
        }

        var combined: TransmissionRegion
        var draws:    [GlassRefractionPass.MaxBoundsCount] TransmissionRegion
        var count:    u64
        var nearest = 1.0_f32
        for key in .transparentKeys
        {
            let item     = .drawItems[key & DrawIndexMask]
            let gpu      = ref .primitives[item.primitive]
            let material = ref .rayScene.materials[gpu.material]
            // The exit shader rejects an interface whose index causes no bending.
            if not (material.flags & RayScene.ClosedGlassFlag) or material.ior <= 1
            {
                continue
            }

            let bounds = OccludedDrawBounds.of(gpu.drawBounds, world.transforms[item.instance], viewProjection)
            if gpu.drawBounds.isEmpty() or bounds.nearest <= 0
            {
                return {regions: [TransmissionRegion{}, {}], nearest: 0}
            }

            let region = TransmissionRegion.projected(bounds.low, bounds.high, width, height)
            if region.isEmpty()
            {
                continue
            }

            combined = combined.united(region)
            if count < draws.count
            {
                draws[count] = region
            }

            count += 1
            let state = .drawPipelines[key & DrawIndexMask]

            // Bind-pose bounds do not establish a minimum depth for a deformed surface.
            nearest = .pipelines.key(state.shading).has(ShaderKey.DeformedBit) ? 0 : Math.min(nearest, bounds.nearest)
        }

        let bounds = count <= draws.count ? draws[until count] : []
        return {GlassRefractionPass.chooseRegions(bounds, combined), nearest}
    }

    // Finds the transmissive draws and the sorted prefix entirely behind their world bounds.
    mtd const transmissionDraws(world: *const RenderWorld, eye, forward: Vector3, bounds: maybe *Bounds, particles = false)
        ->struct {needed: bool, backgroundDraws: u32, glossy: bool, farthest: f32}
    {
        let absForward = forward.absolute()
        var first      = .transparentKeys.count
        var farthest   = -Swag.F32.Max
        var glossy     = false
        for key, position in .transparentKeys
        {
            let index = key & DrawIndexMask
            let state = .drawPipelines[index]
            if not (.pipelines.key(state.shading).features() & .Transmission)
            {
                continue
            }

            first = Math.min(first, position)
            if first == 0 and not bounds and not particles
            {
                return {true, 0, false, 0}
            }

            let box = world.boxes[.drawItems[index].instance]
            if bounds
            {
                bounds.add(box.toBounds())
                let primitive = ref .primitives[.drawItems[index].primitive]
                glossy = glossy or .rayScene.materials[primitive.material].surface.y > GlassReflectionPass.GlossyThreshold
            }

            if first != 0 or particles
            {
                let farDepth = box.isEmpty() ? Swag.F32.Max : (box.center - eye).dot(forward) + box.extent.dot(absForward)
                farthest = Math.max(farthest, farDepth)
            }
        }

        if first == .transparentKeys.count
        {
            return {false, 0, false, 0}
        }

        var backgroundDraws = 0_u32
        for position in first
        {
            let index     = .transparentKeys[position] & DrawIndexMask
            let box       = world.boxes[.drawItems[index].instance]
            let nearDepth = (box.center - eye).dot(forward) - box.extent.dot(absForward)
            if box.isEmpty() or nearDepth <= farthest
            {
                break
            }

            backgroundDraws += 1
        }

        return {true, backgroundDraws, glossy, farthest}
    }
}
