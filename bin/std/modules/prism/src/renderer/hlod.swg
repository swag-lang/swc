#global public

using Core, Core.Math

// One source mesh can be placed hundreds of times in a region. Decode and simplify
// each primitive once, then release its scratch space before processing the next one.
private struct HlodBatch
{
    mesh:       u32
    transforms: Array!{Matrix4x4}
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

private func hlodLayout(source: *const Primitive, material: u32)->u64 fail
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

private func appendHlod(target: *Primitive, source: *const Primitive, transforms: [..] const Matrix4x4, ratio, maxError: f32) fail
{
    let wanted = Math.max(1_u64, cast(u64, cast(f64, source.triangleCount()) * ratio))
    let indices = source.indices.toSlice()
    if wanted < source.triangleCount()
    {
        var simplified = MeshSimplifier.create(source.positions.toSlice(), indices)
        discard simplified.reduce(wanted * 3, maxError)
        if simplified.triangles().count
        {
            try emitHlod(target, source, transforms, simplified.triangles())
            return
        }
    }

    try emitHlod(target, source, transforms, indices)
}

private func emitHlod(target: *Primitive, source: *const Primitive, transforms: [..] const Matrix4x4, indices: [..] const u32) fail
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

    if transforms.count > (Swag.U32.Max - target.positions.count) / vertices.count
    {
        fail Errors.BadParameterError{"HLOD group exceeds the vertex index range"}
    }

    for transform in transforms
    {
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
    // Run during asset preparation. Deferred primitives read their file ranges synchronously.
    // File and decode errors propagate. Invalid settings, empty groups, unknown meshes,
    // singular transforms, variants and animated geometry fail with `BadParameterError`.
    mtd const buildHlod(placements: [..] const StreamCellPlacement, ratio: f32 = 0.25, maxError: f32 = Swag.F32.Max)->Mesh fail
    {
        if not placements.count or not (ratio > 0 and ratio <= 1) or not (maxError >= 0)
        {
            fail Errors.BadParameterError{"invalid HLOD group or reduction settings"}
        }

        var batches: Array!{HlodBatch}
        var byMesh: HashTable!{u32, u64}
        for placement in placements
        {
            let mesh = placement.mesh
            let determinant = placement.transform.determinant()
            if mesh >= .meshes.count or not Math.isFinite(determinant) or determinant == 0 or
               placement.transform.m[0, 3] != 0 or placement.transform.m[1, 3] != 0 or
               placement.transform.m[2, 3] != 0 or placement.transform.m[3, 3] != 1
            {
                fail Errors.BadParameterError{"invalid HLOD placement"}
            }

            if not byMesh.contains(mesh)
            {
                byMesh.add(mesh, batches.count)
                batches.add(HlodBatch{mesh})
            }

            let found = unwrap byMesh.tryFind(mesh)
            batches[found.value].transforms.add(placement.transform)
        }

        var result: Mesh
        var byLayout: HashTable!{u64, u64}
        for ref batch in batches
        {
            for ref primitive in .meshes[batch.mesh].primitives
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
                if not byLayout.contains(key)
                {
                    byLayout.add(key, result.primitives.count)
                    var part = Primitive{material: primitive.material}
                    part.texCoordSets.resize(source.texCoordSets.count)
                    result.primitives.add(#move part)
                }

                let found = unwrap byLayout.tryFind(key)
                try appendHlod(ref result.primitives[found.value], source, batch.transforms.toSlice(), ratio, maxError)
            }
        }

        if result.primitives.isEmpty()
        {
            fail Errors.BadParameterError{"the HLOD group has no triangles"}
        }

        return result
    }
}
