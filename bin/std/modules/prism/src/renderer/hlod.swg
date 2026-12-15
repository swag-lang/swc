#global public

using Core, Core.Math, Assets

// Collect placements across distinct blocks so each source primitive is read,
// simplified and remapped once. Only the current primitive needs decoded storage.
internal struct HlodInstance
{
    group:     u64
    transform: Matrix4x4
}

internal struct HlodBatch
{
    mesh:      u32
    instances: Array!{HlodInstance}
}

internal struct HlodOutput
{
    mesh:        Mesh
    key:         Cook.Key
    cached:      bool
    cachePath:   String     // Disk exports defer cache hits until their turn to write.
    partCount:   u64
    remaining:   u64        // Primitive instances still needed before disk publication.
    firstLayout: u64
    others:      HashTable!{u64, u64}
}

internal impl HlodOutput
{
    // Single-material blocks with one layout need no hash allocation.
    mtd partFor(key, sets: u64)->u64
    {
        let index = .mesh.primitives.count
        if not index
        {
            .firstLayout = key
        }
        else if key == .firstLayout
        {
            return 0
        }
        else
        {
            if let found = .others.tryFind(key)
            {
                return found.value
            }

            .others.add(key, index)
        }

        var primitive = Primitive{material: cast(u32, key >> 32)}
        primitive.texCoordSets.resize(sets)
        .mesh.primitives.add(#move primitive)
        return index
    }
}

internal struct HlodBuild
{
    groups:  u64
    batches: Array!{HlodBatch}
    byMesh:  HashTable!{u32, u64}
}

private func readHlodSource(file: *const PrimitiveFile)->Primitive fail
{
    var owned: Array!{Array!{u8}}
    for range in file.ranges
    {
        var stream = try File.openRead(range.path.toString())
        var bytes: Array!{u8}
        bytes.resize(range.size)
        if not try stream.readExactAt(range.offset, bytes.toSlice())
        {
            fail Errors.BadParameterError{"truncated HLOD geometry range"}
        }

        if range.isEncoded()
        {
            owned.add(try range.decode(bytes.toSlice()))
        }
        else
        {
            owned.add(#move bytes)
        }
    }

    var ranges: Array!{[..] const u8}
    for bytes in owned
    {
        ranges.add(bytes.toSlice())
    }

    return try file.decode(ranges.toSlice())
}

internal func hlodLayout(source: *const Primitive, material: u32)->u64 fail
{
    let count = source.positions.count
    if not count or not source.indices.count or source.indices.count % 3 or
       source.influences.count or source.targets.count or source.texCoordSets.count > 29
    {
        fail Errors.BadParameterError{"HLOD requires indexed static triangles with at most 29 UV sets"}
    }

    for index in source.indices where index >= count
    {
        fail Errors.BadParameterError{"HLOD triangle index exceeds the vertex count"}
    }

    var key = cast(u64, material) << 32
    let sizes: [3] u64 = [source.normals.count, source.tangents.count, source.colors.count]
    for size, index in sizes where size
    {
        if size != count
        {
            fail Errors.BadParameterError{"incomplete HLOD vertex attribute"}
        }

        key |= 1_u64 << index
    }

    for set, index in source.texCoordSets where set.count
    {
        if set.count != count
        {
            fail Errors.BadParameterError{"incomplete HLOD texture coordinates"}
        }

        key |= 8_u64 << index
    }

    return key
}

private func appendHlod(outputs: [..] HlodOutput, key: u64, source: *const Primitive, instances: [..] const HlodInstance,
                        ratio, maxError: f32, diskCache: maybe *Cook.Cache) fail
{
    let wanted = Math.max(1_u64, cast(u64, cast(f64, source.triangleCount()) * ratio))
    let indices = source.indices.toSlice()
    if wanted < source.triangleCount()
    {
        var simplified = MeshSimplifier.create(source.positions.toSlice(), indices)
        discard simplified.reduce(wanted * 3, maxError)
        if simplified.triangles().count
        {
            try emitHlod(outputs, key, source, instances, simplified.triangles(), diskCache)
            return
        }
    }

    try emitHlod(outputs, key, source, instances, indices, diskCache)
}

private func emitHlod(outputs: [..] HlodOutput, key: u64, source: *const Primitive, instances: [..] const HlodInstance,
                      indices: [..] const u32, diskCache: maybe *Cook.Cache) fail
{
    // Compact all attribute streams with the same remap, in first-use order.
    var remap: Array!{u32}
    var vertices, local: Array!{u32}
    remap.resize(source.positions.count)
    for index in indices
    {
        if not remap[index]
        {
            vertices.add(index)
            remap[index] = cast(u32, vertices.count)
        }

        local.add(remap[index] - 1)
    }

    var part: u64
    for instance, index in instances
    {
        let output = ref outputs[instance.group]
        if output.cached
        {
            continue
        }

        // Instances of a group are consecutive within a source batch.
        if not index or instances[index - 1].group != instance.group
        {
            part = output.partFor(key, source.texCoordSets.count)
        }

        let target = ref output.mesh.primitives[part]
        if vertices.count > Swag.U32.Max - target.positions.count
        {
            fail Errors.BadParameterError{"HLOD group exceeds the vertex index range"}
        }

        let transform = instance.transform
        let first = cast(u32, target.positions.count)
        let mirrored = transform.determinant() < 0
        let normalMatrix = transform.inverted().transposed()
        for vertex in vertices
        {
            target.positions.add(transform.transformPoint(source.positions[vertex]))
            if source.normals.count
            {
                target.normals.add(normalMatrix.transformDirection(source.normals[vertex]).normalized())
            }

            if source.tangents.count
            {
                let tangent = source.tangents[vertex]
                let axis = transform.transformDirection(tangent.xyz()).normalized()
                target.tangents.add({axis.x, axis.y, axis.z, mirrored ? -tangent.w : tangent.w})
            }

            if source.colors.count
            {
                target.colors.add(source.colors[vertex])
            }

            for set, index in source.texCoordSets where set.count
            {
                target.texCoordSets[index].add(set[vertex])
            }
        }

        for triangle in local.count / 3
        {
            let start = triangle * 3
            target.indices.add(first + local[start])
            target.indices.add(first + local[start + (mirrored ? 2 : 1)])
            target.indices.add(first + local[start + (mirrored ? 1 : 2)])
        }

        if diskCache
        {
            output.remaining -= 1
            if not output.remaining
            {
                try HlodCook.publishBlock(diskCache, output)
            }
        }
    }
}

impl Scene
{
    // Builds one hierarchical level of detail for a group of static mesh placements.
    //
    // Supply transforms relative to a nearby group origin. The returned mesh owns its
    // geometry and reuses this scene's material indices. Compatible vertex layouts with
    // the same material share a draw. Append the mesh to the catalog before upload.
    //
    // The target triangle fraction per primitive is in (0, 1]. The simplifier preserves
    // borders and limits error in source mesh units to `maxError`, so it may retain
    // more triangles. A ratio of one only batches and compacts geometry.
    //
    // Uses the mesh cache configured by [[Prism.CookOptions]] and reports this call's
    // counters in cookStats when supplied. A cache miss with onDemand disabled builds
    // the requested mesh without publishing it.
    //
    // Run during asset preparation. Deferred primitives read their file ranges synchronously.
    // File and decode errors propagate. Invalid settings, empty groups, unknown meshes,
    // singular transforms, variants and animated geometry fail with `BadParameterError`.
    mtd const buildHlod(placements: [..] const StreamCellPlacement, ratio: f32 = 0.25, maxError: f32 = Swag.F32.Max,
                        cook: CookOptions = {}, cookStats: maybe *Cook.CacheStats = null)->Mesh fail
    {
        var build: HlodBuild
        try build.addGroup(.meshes.count, placements)
        var generated = try build.finish(me, ratio, maxError, cook, cookStats)
        return #move generated[0].mesh
    }
}

internal impl HlodBuild
{
    mtd addGroup(meshCount: u64, placements: [..] const StreamCellPlacement) fail
    {
        if not placements.count
        {
            fail Errors.BadParameterError{"empty HLOD group"}
        }

        for placement in placements
        {
            let mesh = placement.mesh
            let determinant = placement.transform.determinant()
            if mesh >= meshCount or not Math.isFinite(determinant) or determinant == 0 or
               placement.transform.m[0, 3] != 0 or placement.transform.m[1, 3] != 0 or
               placement.transform.m[2, 3] != 0 or placement.transform.m[3, 3] != 1
            {
                fail Errors.BadParameterError{"invalid HLOD placement"}
            }

            if not .byMesh.contains(mesh)
            {
                .byMesh.add(mesh, .batches.count)
                .batches.add(HlodBatch{mesh})
            }

            let found = unwrap .byMesh.tryFind(mesh)
            .batches[found.value].instances.add(HlodInstance{.groups, placement.transform})
        }

        .groups += 1
    }

    mtd const finish(scene: *const Scene, ratio, maxError: f32, cook: CookOptions, cookStats: maybe *Cook.CacheStats, disk: bool = false)->Array!{HlodOutput} fail
    {
        if not (ratio > 0 and ratio <= 1) or not (maxError >= 0)
        {
            fail Errors.BadParameterError{"invalid HLOD reduction settings"}
        }

        var outputs: Array!{HlodOutput}
        outputs.resize(.groups)
        var session: HlodCook
        if cook.meshes
        {
            session.cache = Renderer.openCookCache(cook)
        }

        let cache = session.cache
        if cache
        {
            try HlodCook.restore(cache, scene, .batches.toSlice(), outputs.toSlice(), ratio, maxError, disk)
        }

        let diskCache: maybe *Cook.Cache = disk and cook.onDemand ? cache : null
        for ref batch in .batches
        {
            if cache
            {
                var needed = false
                for ref instance in batch.instances where not outputs[instance.group].cached
                {
                    needed = true
                    break
                }

                if not needed
                {
                    continue
                }
            }

            for ref primitive in scene.meshes[batch.mesh].primitives
            {
                if primitive.variants.count
                {
                    fail Errors.BadParameterError{"HLOD requires a fixed material"}
                }

                var decoded: Primitive
                var source: *const Primitive = primitive
                if not primitive.deferred.isEmpty()
                {
                    decoded = try readHlodSource(ref primitive.deferred)
                    source = ref decoded
                }

                let key = try hlodLayout(source, primitive.material)
                try appendHlod(outputs.toSlice(), key, source, batch.instances.toSlice(), ratio, maxError, diskCache)
            }
        }

        for ref output in outputs where not output.partCount and output.mesh.primitives.isEmpty()
        {
            fail Errors.BadParameterError{"the HLOD group has no triangles"}
        }

        if cache and cook.onDemand
        {
            for ref output in outputs where not output.cached
            {
                try HlodCook.publish(cache, output)
            }
        }

        if cookStats
        {
            deref cookStats = cache ? cache.stats() : Cook.CacheStats{}
        }

        return outputs
    }
}
