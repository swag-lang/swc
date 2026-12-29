#global internal

using Core, Core.Math, Core.Errors, Gpu

// The queried hierarchy, in depth-first order with skip links, and the textures its leaves name.
struct ReflectionCaptureTable
{
    buffer: ElementArray = {concurrentRead: true}
    cubes:  Array!{CubeMap}
    bytes:  u64
}

// CPU copies of the authored cubes and placements used to restore captures after eviction.
struct ReflectionCaptureSources
{
    cubes:      Array!{ReflectionCube}
    placements: Array!{ReflectionCapture}
    refused:    HashSet!{u32}
    pending:    bool
}

impl ReflectionCube
{
    mtd const description()->TextureDesc => {width: .size, height: .size, levels: .levels, format: .format, dimension: .Cube, mipmaps: .levels > 1}
}

impl ReflectionCapture
{
    mtd const influenceBounds()->Bounds
    {
        if .sphere.radius == 0
        {
            return .influence
        }

        let radius = .sphere.radius
        let extent = Vector3{radius, radius, radius}
        return {min: .sphere.center - extent, max: .sphere.center + extent}
    }
}

impl Scene
{
    mtd const validateReflectionCaptures() fail
    {
        for ref cube in .reflectionCubes
        {
            switch cube.format
            {
            case .Rgba8, .Rgba8Srgb, .Rgba16Float, .Bc6hUfloat, .Bc6hSfloat: break
            default: fail InvalidFormatError{"Unsupported reflection cubemap format."}
            }

            if cube.size == 0 or cube.size > Swag.U16.Max or cube.levels == 0
            {
                fail InvalidFormatError{"Invalid reflection cubemap dimensions."}
            }

            var size  = cube.size
            var bytes = 0_u64
            for level in cube.levels
            {
                bytes += 6 * cube.format.byteCount(size, size)
                if size == 1 and level + 1 != cube.levels
                {
                    fail InvalidFormatError{"The reflection cubemap has too many levels."}
                }

                size = Math.max(size >> 1, 1)
            }

            if bytes != cube.pixels.count
            {
                fail InvalidFormatError{"The reflection cubemap byte count does not match its mip chain."}
            }
        }

        for ref capture in .reflectionCaptures
        {
            let size = capture.influenceBounds().size()
            let q    = capture.rotation
            if capture.cube >= .reflectionCubes.count or
               not size.isFinite() or
               size.x <= 0 or
               size.y <= 0 or
               size.z <= 0 or
               not Math.isFinite(capture.sphere.radius) or
               capture.sphere.radius < 0 or
               not capture.origin.isFinite() or
               not (Vector4{q.x, q.y, q.z, q.w}).isFinite() or
               not Math.isFinite(capture.fadeDistance) or
               capture.fadeDistance < 0 or
               not Math.isFinite(capture.intensity) or
               capture.intensity < 0
            {
                fail InvalidFormatError{"Invalid local reflection capture placement."}
            }
        }
    }
}

impl ReflectionCaptureTable
{
    mtd upload(renderer: *Renderer, scene: *const Scene) fail
    {
        discard try .publish(renderer, scene.reflectionCubes.toSlice(), scene.reflectionCaptures.toSlice(), renderer.reflectionCaptureBudget)
    }

    // Publishes a new hierarchy over the admitted cubes. A cube that remains resident keeps
    // its handle, and an older frame can still read its own table until the device retires it.
    mtd publish(renderer: *Renderer, sources: [..] const ReflectionCube, captures: [..] const ReflectionCapture,
                budget: u64, uploads = Swag.U32.Max, refused: maybe *HashSet!{u32} = null)->bool fail
    {
        if captures.count == 0
        {
            return false
        }

        var next: ReflectionCaptureTable
        defer #fail next.release(renderer.device, me)
        next.cubes.resize(sources.count)
        var considered: HashSet!{u32}
        var needed, uploaded: u64
        var pending = false
        var added   = false
        let features = renderer.device.features()
        for ref capture in captures
        {
            let source = ref sources[capture.cube]
            if capture.intensity == 0 or source.pixels.isEmpty() or not features.samplesFormat(source.format) or
               (refused?.contains(capture.cube) orelse false) or considered.contains(capture.cube)
            {
                continue
            }

            discard considered.add(capture.cube)
            if source.pixels.count > budget - needed
            {
                continue
            }

            let previous = capture.cube < .cubes.count ? .cubes[capture.cube] : CubeMap{}
            let cube     = ref next.cubes[capture.cube]
            if previous.texture.isValid()
            {
                deref cube = previous
            }
            else if uploaded == uploads
            {
                needed += source.pixels.count
                pending = true
                continue
            }
            else
            {
                uploaded += 1
                catch { deref cube = try uploadCube(renderer, source) } as error
                {
                    if not renderer.lightingFallbacks or not (error is GpuMemoryBudgetError)
                    {
                        fail error
                    }

                    discard refused?.add(capture.cube)
                    continue
                }

                added = true
            }

            needed     += source.pixels.count
            next.bytes += source.pixels.count
        }

        if not added and next.bytes == .bytes
        {
            return pending
        }

        catch next.writeHierarchy(renderer, captures) as error
        {
            if not renderer.lightingFallbacks or not (error is GpuMemoryBudgetError)
            {
                fail error
            }

            next.release(renderer.device, me)
            if .bytes > budget
            {
                .release(renderer.device)
            }

            return false
        }

        .release(renderer.device, ref next)
        deref me = #move next
        return pending
    }

    private mtd writeHierarchy(renderer: *Renderer, captures: [..] const ReflectionCapture) fail
    {
        var bounds:     Array!{Bounds}
        var placements: Array!{u32}
        for ref capture, index in captures where capture.intensity != 0 and .cubes[capture.cube].texture.isValid()
        {
            bounds.add(capture.influenceBounds())
            placements.add(cast(u32, index))
        }

        if bounds.isEmpty()
        {
            return
        }

        var nodes: Array!{BvhNode}
        var order: Array!{u32}
        discard buildBvh(bounds.toSlice(), 0, ref nodes, ref order)
        var data: Array!{Vector4}
        data.reserve(1 + nodes.count * 3 + order.count * 5)
        data.add({cast #bit(f32, cast(u32, nodes.count * 3 + 1)), cast #bit(f32, renderer.clampEntry.index), 0, 0})
        writeNode(ref data, nodes.toSlice(), 0)
        for index in order
        {
            let capture = ref captures[placements[index]]
            let cube    = ref .cubes[capture.cube]
            let radius  = capture.sphere.radius
            let lo      = radius > 0 ? capture.sphere.center : capture.influence.min
            let hi      = capture.influence.max
            let origin  = capture.origin
            let inverse = capture.rotation.normalized().conjugate()

            // A sphere uses the box's lower corner row for its center. The hierarchy
            // still uses its enclosing box, and both shapes take the same five rows.
            data.add([{lo.x, lo.y, lo.z, capture.fadeDistance}, {hi.x, hi.y, hi.z, radius},
                      {origin.x, origin.y, origin.z, cast #bit(f32, cube.entry.index)},
                      {inverse.x, inverse.y, inverse.z, inverse.w}, {cast(f32, cube.levels - 1), capture.intensity, 0, 0}])
        }

        try .buffer.write(renderer.device, data.toSlice())
    }

    private func writeNode(data: *Array!{Vector4}, nodes: [..] const BvhNode, index: u32)
    {
        let node  = ref nodes[index]
        let first = data.count
        data.add([{node.lo.x, node.lo.y, node.lo.z, 0}, {node.hi.x, node.hi.y, node.hi.z, 0},
                  {cast #bit(f32, node.first), cast #bit(f32, node.count), 0, 0}])
        if node.count == 0
        {
            writeNode(data, nodes, node.first)
            writeNode(data, nodes, node.first + 1)
        }

        data[first].w = cast #bit(f32, cast(u32, data.count))
    }

    private func uploadCube(renderer: *Renderer, source: *const ReflectionCube)->CubeMap fail
    {
        let desc    = source.description()
        let texels  = source.pixels.toSlice()
        let texture = try renderer.createMaterialTexture(desc, desc.format.bytesPerBlock() != 0 or desc.levels == 1 ? texels : [])
        defer #fail renderer.device.destroyTexture(texture)
        if desc.format.bytesPerBlock() == 0 and desc.levels > 1
        {
            var offset = 0_u64
            for level in desc.levels
            {
                let size  = Math.max(desc.width >> level, 1)
                let bytes = desc.format.byteCount(size, size)
                for face in 6_u32
                {
                    try renderer.device.writeTexture({texture, cast(u32, level), face}, texels[offset until offset + bytes])
                    offset += bytes
                }
            }
        }

        let entry = try renderer.device.createTextureDescriptor(texture)
        return {texture, size: desc.width, levels: desc.levels, entry}
    }

    mtd release(device: IDevice, keep: maybe *const ReflectionCaptureTable = null)
    {
        for cube, index in .cubes where cube.texture.isValid()
        {
            if keep and index < keep.cubes.count and cube.texture.id == keep.cubes[index].texture.id
            {
                continue
            }

            device.destroyDescriptor(cube.entry)
            device.destroyTexture(cube.texture)
        }

        .buffer.release(device)
        deref me = {}
    }
}

public impl Renderer
{
    // Limits resident local reflection cubemap data to `bytes` of texels. Zero evicts them all.
    // Call between frames on the renderer's thread. The limit applies at the next streaming
    // step or scene upload. The sky and probes fill uncovered areas. Use
    // [[Prism.Renderer.serviceStreaming]] to apply the limit without drawing. Interactive
    // renderers retain the authored data to restore evicted cubes.
    mtd setReflectionCaptureMemoryBudget(bytes: u64)
    {
        .reflectionCaptureBudget = bytes
        .reflectionCaptureSources.refused.clear()
        .reflectionCaptureSources.pending = not .reflectionCaptureSources.placements.isEmpty()
    }
}

impl Renderer
{
    mtd streamReflectionCaptures(wasTrimming, canUpload: bool) fail
    {
        if not .lightingFallbacks or .reflectionCaptureSources.placements.isEmpty()
        {
            return
        }

        let before = .reflectionCaptureTable.bytes
        if .streamTrim != .None or wasTrimming
        {
            if before
            {
                .reflectionCaptureTable.release(.device)
            }

            .reflectionCaptureSources.pending = true
            .reflectionCaptureSources.refused.clear()
        }
        else if .reflectionCaptureSources.pending and (canUpload or before > .reflectionCaptureBudget)
        {
            // Even a frame without spare upload time can release cubes when the budget falls.
            .reflectionCaptureSources.pending = try .reflectionCaptureTable.publish(me, .reflectionCaptureSources.cubes.toSlice(),
                .reflectionCaptureSources.placements.toSlice(), .reflectionCaptureBudget, canUpload ? 1 : 0, ref .reflectionCaptureSources.refused)
        }

        .uploadedTextureBytes = .uploadedTextureBytes - before + .reflectionCaptureTable.bytes
    }
}
