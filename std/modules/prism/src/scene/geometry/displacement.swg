#global public

using Core, Core.Math

// Controls the offline geometric displacement of a static mesh primitive.
struct DisplacementOptions
{
    public
    {
        meters:       f32 = 0.1     // Distance in local units spanned by heights zero through one.
        midlevel:     f32 = 0.5     // Height in [0, 1] that leaves the vertex in place.
        subdivisions: u8            // Rounds of conforming triangle subdivision, from zero to five.
        texCoord:     u32           // Texture coordinate set used to sample the height grid.
    }
}

private func displacementMidpoint(mesh: *Primitive, edges: *HashTable!{u64, u32}, a, b: u32)->u32
{
    let key = (cast(u64, Math.min(a, b)) << 32) | Math.max(a, b)
    if let found = edges.tryFind(key)
    {
        return found.value
    }

    let index    = cast(u32, mesh.positions.count)
    let position = (mesh.positions[a] + mesh.positions[b]) * 0.5
    let normal   = displacementNormal(mesh.normals[a] + mesh.normals[b], mesh.normals[a])
    mesh.positions.add(position)
    mesh.normals.add(normal)
    for ref uv in mesh.texCoordSets where not uv.isEmpty()
    {
        let point = (uv[a] + uv[b]) * 0.5
        uv.add(point)
    }

    if not mesh.colors.isEmpty()
    {
        let color = (mesh.colors[a] + mesh.colors[b]) * 0.5
        mesh.colors.add(color)
    }

    discard edges.add(key, index)
    return index
}

private func displacementNormal(vector, fallback: Vector3)->Vector3
{
    let length = vector.lengthSquared()
    return length > 1e-20 and Math.isFinite(length) ? vector / Math.sqrt(length) : fallback
}

private func displacementNormals(primitive: *const Primitive, fallback: [..] const Vector3)->Array!{Vector3}
{
    var result: Array!{Vector3}
    result.resize(primitive.positions.count)
    for tri in primitive.indices.count / 3
    {
        let i = tri * 3
        let a = primitive.indices[i]
        let b = primitive.indices[i + 1]
        let c = primitive.indices[i + 2]
        let p = primitive.positions[a]
        let n = (primitive.positions[b] - p).cross(primitive.positions[c] - p)
        result[a] += n
        result[b] += n
        result[c] += n
    }

    for ref n, index in result
    {
        let other = index < fallback.count ? fallback[index] : Vector3.UnitY
        deref n = displacementNormal(deref n, other)
    }

    return result
}

private func displacementSubdivide(mesh: *Primitive)
{
    let old = #move mesh.indices
    mesh.indices.reserve(old.count * 4)
    var edges: HashTable!{u64, u32}
    for tri in old.count / 3
    {
        let i  = tri * 3
        let a  = old[i]
        let b  = old[i + 1]
        let c  = old[i + 2]
        let ab = displacementMidpoint(mesh, ref edges, a, b)
        let bc = displacementMidpoint(mesh, ref edges, b, c)
        let ca = displacementMidpoint(mesh, ref edges, c, a)
        let sub: [12] u32 = [a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca]
        mesh.indices.add(sub)
    }
}

private const DisplacementShaders = ShaderSources{
    glslCompute: #run shaderText(#include("shaders/displace.comp")),
    swagCompute: #run swagShader("displaceVertices", "displace.swg", #include("shaders/displace.swg")),
    name: "displace.comp"}

private func displacementOnDevice(mesh: *Primitive, values: [..] const f32, width, height: u32, options: DisplacementOptions, device: IDevice) fail
{
    let features    = device.features()
    let inputBytes  = mesh.positions.count * 3 * #sizeof(Shading.F32x4)
    let heightBytes = values.count * #sizeof(f32)
    let outputBytes = mesh.positions.count * #sizeof(Shading.F32x4)
    if not features.compute or
       not features.storageBuffers or
       inputBytes > features.maxStorageBufferBytes or
       heightBytes > features.maxStorageBufferBytes
    {
        fail Errors.BadParameterError{"displacement exceeds the device compute or storage limits"}
    }

    var rows: Array!{Shading.F32x4}
    rows.reserve(mesh.positions.count * 3)
    let uv = mesh.texCoords(options.texCoord)
    for position, index in mesh.positions
    {
        let normal = mesh.normals[index]
        rows.add([position.x, position.y, position.z, 1])
        rows.add([normal.x, normal.y, normal.z, 0])
        rows.add([uv[index].x, uv[index].y, 0, 0])
    }

    let input = try device.createBuffer({size: inputBytes, usage: .Storage}, Slice.asBytes(rows.toSlice()))
    defer device.destroyBuffer(input)
    let inputEntry = try device.createBufferDescriptor(input, 0, inputBytes)
    defer device.destroyDescriptor(inputEntry)
    let heights = try device.createBuffer({size: heightBytes, usage: .Storage}, Slice.asBytes(values))
    defer device.destroyBuffer(heights)
    let heightEntry = try device.createBufferDescriptor(heights, 0, heightBytes)
    defer device.destroyDescriptor(heightEntry)
    let output = try device.createBuffer({size: outputBytes, usage: .Storage | .CopySource}, [])
    defer device.destroyBuffer(output)
    let outputEntry = try device.createBufferDescriptor(output, 0, outputBytes)
    defer device.destroyDescriptor(outputEntry)
    let readback = try device.createBuffer({size: outputBytes, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(readback)
    let pipeline = try device.createComputePipeline({shaders: DisplacementShaders, pushConstantBytes: #sizeof(Shading.DisplacePush)})
    defer device.destroyPipeline(pipeline)

    let count = cast(u32, mesh.positions.count)
    let push  = Shading.DisplacePush{inputEntry.index, heightEntry.index, outputEntry.index, count,
                                     width, height, options.meters, options.midlevel}
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(output, .AnyRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(push)
    commands.dispatch((count + 63) / 64)
    commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
    commands.copyBuffer(output, 0, readback, 0, outputBytes)
    let lists: [1] *const CommandList = [ref commands]
    try device.wait(try device.submit({lists: lists}))
    try device.invalidateBuffer(readback, 0, outputBytes)
    let map       = try device.mapBuffer(readback)
    let positions = cast([*] const Shading.F32x4, map.buffer)
    for ref position, index in mesh.positions
    {
        let point = positions[index]
        deref position = {point.x, point.y, point.z}
    }
}

impl Primitive
{
    // Returns a static primitive subdivided and displaced along its vertex normals by a height grid.
    //
    // Heights are normalized linear values in row-major order with the first row at V=0.
    // The grid is bilinearly sampled in the selected texture coordinate set with clamp addressing.
    // The geometry and rebuilt tangent frame are available to every pass, including shadows and rays.
    // Joined edges share their new vertices. UV seams must supply matching heights where they meet.
    // An optional device evaluates the displacement with its selected GLSL or Swag compute shader.
    // Invoke it on that device's submission thread. Without a device, the same work runs natively.
    // Deferred, skinned or morphed input, invalid grids and work above the triangle budget fail.
    mtd const displaced(values: [..] const f32, width, height: u32, options: DisplacementOptions = {}, device: maybe IDevice = null)->Primitive fail
    {
        const MaxVertices  = 1_000_000_u64
        const MaxTriangles = 1_000_000_u64
        let count = .positions.count
        if not width or
           not height or
           values.count != cast(u64, width) * height or
           values.count > 16_777_216 or
           not Math.isFinite(options.meters) or
           not Math.isFinite(options.midlevel) or
           options.midlevel < 0 or
           options.midlevel > 1 or
           options.subdivisions > 5 or
           not .deferred.isEmpty() or
           .influences.count or
           .targets.count or
           not count or
           count > MaxVertices or
           not .indices.count or
           .indices.count % 3 or
           .texCoords(options.texCoord).count != count or
           (.normals.count and .normals.count != count) or
           (.colors.count and .colors.count != count)
        {
            fail Errors.BadParameterError{"invalid displacement grid or static primitive"}
        }

        if .triangleCount() > MaxTriangles / (1_u64 << (2 * options.subdivisions))
        {
            fail Errors.BadParameterError{"displacement subdivision exceeds the triangle budget"}
        }

        for value in values where not Math.isFinite(value) or value < 0 or value > 1
        {
            fail Errors.BadParameterError{"displacement heights must be finite values in [0, 1]"}
        }

        for index in .indices where index >= count
        {
            fail Errors.BadParameterError{"displacement index exceeds its vertex range"}
        }

        for ref set in .texCoordSets
        {
            if set.count and set.count != count
            {
                fail Errors.BadParameterError{"invalid displacement texture coordinate stream"}
            }

            for uv in set where not Math.isFinite(uv.x) or not Math.isFinite(uv.y)
            {
                fail Errors.BadParameterError{"displacement texture coordinates must be finite"}
            }
        }

        for point in .positions where not point.isFinite()
        {
            fail Errors.BadParameterError{"displacement positions must be finite"}
        }

        var result = deref me
        result.tangents.clear()
        if not result.normals.count
        {
            result.normals = displacementNormals(ref result, [])
        }
        else
        {
            for ref normal in result.normals
            {
                deref normal = displacementNormal(deref normal, Vector3.UnitY)
            }
        }

        for options.subdivisions
        {
            displacementSubdivide(ref result)
            if result.positions.count > MaxVertices
            {
                fail Errors.BadParameterError{"displacement subdivision exceeds the vertex budget"}
            }
        }

        if let gpu = device
        {
            try displacementOnDevice(ref result, values, width, height, options, gpu)
        }
        else
        {
            let uv = result.texCoords(options.texCoord)
            for ref position, index in result.positions
            {
                let height = Shading.displacementHeight(values.buffer, width, height, [uv[index].x, uv[index].y])
                deref position += result.normals[index] * ((height - options.midlevel) * options.meters)
            }
        }

        for position in result.positions where not position.isFinite()
        {
            fail Errors.BadParameterError{"displaced positions must be finite"}
        }

        result.normals = displacementNormals(ref result, result.normals.toSlice())
        discard result.generateTangents(options.texCoord)
        return result
    }
}
