#global internal

using Core, Core.Math, Core.Errors, Gpu

// The queried hierarchy, in depth-first order with skip links, and the textures its leaves name.
struct ReflectionCaptureTable
{
    buffer: ElementArray = {concurrentRead: true}
    cubes:  Array!{CubeMap}
    bytes:  u64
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
        if scene.reflectionCaptures.isEmpty()
        {
            return
        }

        var bounds:     Array!{Bounds}
        var placements: Array!{u32}
        var refused:    HashSet!{u32}
        let features = renderer.device.features()
        .cubes.resize(scene.reflectionCubes.count)
        for ref capture, index in scene.reflectionCaptures
        {
            let source = ref scene.reflectionCubes[capture.cube]
            if capture.intensity == 0 or not features.samplesFormat(source.format) or refused.contains(capture.cube)
            {
                continue
            }

            let cube = ref .cubes[capture.cube]
            if not cube.texture.isValid()
            {
                catch .uploadCube(renderer, source, cube) as error
                {
                    if not renderer.lightingFallbacks or not (error is GpuMemoryBudgetError)
                    {
                        fail error
                    }

                    discard refused.add(capture.cube)
                    continue
                }
            }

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
            let capture = ref scene.reflectionCaptures[placements[index]]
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

        catch .buffer.write(renderer.device, data.toSlice()) as error
        {
            if not renderer.lightingFallbacks or not (error is GpuMemoryBudgetError)
            {
                fail error
            }

            .release(renderer.device)
        }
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

    private mtd uploadCube(renderer: *Renderer, source: *const ReflectionCube, result: *CubeMap) fail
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

        let entry    = try renderer.device.createTextureDescriptor(texture)
        deref result = {texture, size: desc.width, levels: desc.levels, entry}
        .bytes += texels.count
    }

    mtd release(device: IDevice)
    {
        for cube in .cubes where cube.texture.isValid()
        {
            device.destroyDescriptor(cube.entry)
            device.destroyTexture(cube.texture)
        }

        .buffer.release(device)
        deref me = {}
    }
}
