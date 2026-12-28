#global internal
#global namespace Scatter

using Core, Core.Math, Core.Errors

struct Palette
{
    prototypes: [..] const Prototype
    weights:    Array!{f64}     // Cumulative probability masses.
    total:      f64
    aligns:     bool
}

impl Palette
{
    func create(scene: *const Scene, prototypes: [..] const Prototype)->Palette fail
    {
        if not prototypes.count
        {
            fail BadParameterError{"Scatter needs at least one prototype"}
        }

        var result = Palette{prototypes: prototypes}
        result.weights.reserve(prototypes.count)
        for prototype in prototypes
        {
            if prototype.mesh >= scene.meshes.count or
               not Math.isFinite(prototype.weight) or
               prototype.weight <= 0 or
               not Math.isFinite(prototype.minScale) or
               prototype.minScale <= 0 or
               not Math.isFinite(prototype.maxScale) or
               prototype.maxScale < prototype.minScale
            {
                fail BadParameterError{"Scatter prototype mesh, weight, or scale is invalid"}
            }

            result.aligns = result.aligns or prototype.alignToNormal
            result.total  += prototype.weight
            result.weights.add(result.total)
        }

        return result
    }

    mtd const share(index: u64)->f64
    {
        let before = index == 0 ? 0.0_f64 : .weights[index - 1]
        return (.weights[index] - before) / .total
    }

    mtd const choose(value: u32)->u64
    {
        let mass  = cast(f64, value) / Shading.ScatterUnit * .total
        var first = 0_u64
        var end   = .weights.count - 1
        while first < end
        {
            let middle = first + (end - first) / 2
            if .weights[middle] <= mass
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        return first
    }
}

struct Face
{
    apex:   Vector3
    edgeB:  Vector3
    edgeC:  Vector3
    normal: Vector3
    weight: f64
    key:    u64
}

impl Face
{
    func compare(left, right: Face)->s32
    {
        if left.key != right.key
        {
            return left.key <=> right.key
        }

        if left.weight != right.weight
        {
            return left.weight <=> right.weight
        }

        // Coincident faces may share a key. Resolve hash collisions independently of input order.
        let a = [left.apex.x, left.apex.y, left.apex.z, left.edgeB.x, left.edgeB.y, left.edgeB.z, left.edgeC.x, left.edgeC.y, left.edgeC.z]
        let b = [right.apex.x, right.apex.y, right.apex.z, right.edgeB.x, right.edgeB.y, right.edgeB.z, right.edgeC.x, right.edgeC.y, right.edgeC.z]
        for value, i in a where value != b[i]
        {
            return value <=> b[i]
        }

        return 0
    }
}

struct Plan
{
    faces:      Array!{Face}     // One face per nonempty sample interval.
    spans:      Array!{Shading.ScatterSpan}
    requested:  f64
    count:      u32
    nextFace:   u64
    nextSample: u32
}

impl Plan
{
    private const UnitScale = 1.0_f32 / Shading.ScatterUnit

    func create(triangles: [..] const Triangle, options: Options)->Plan fail
    {
        if triangles.count > Swag.U32.Max
        {
            fail BadParameterError{"Scatter triangles exceed the seed index range"}
        }

        var result: #returntype
        for triangle in triangles
        {
            if not triangle.a.isFinite() or
               not triangle.b.isFinite() or
               not triangle.c.isFinite() or
               not Math.isFinite(triangle.density) or
               triangle.density < 0 or
               triangle.density > 1
            {
                fail BadParameterError{"Scatter triangle corners or density are invalid"}
            }

            if triangle.density == 0
            {
                continue
            }

            let edgeB = triangle.b - triangle.a
            let edgeC = triangle.c - triangle.a
            let cross = edgeB.cross(edgeC)
            let size  = cross.length()
            if not Math.isFinite(size)
            {
                fail BadParameterError{"Scatter triangle area exceeds the coordinate range"}
            }

            if size == 0 or cross.y < options.minUpDot * size
            {
                continue
            }

            let corners = [triangle.a, triangle.b, triangle.c]
            let bytes   = Swag.makeSlice(cast([*] const u8, corners.buffer), #sizeof(corners))
            let key     = Hash.xxHash64(bytes, options.seed)
            let weight  = cast(f64, size) * 0.5 * triangle.density
            result.faces.add({triangle.a, edgeB, edgeC, cross / size, weight, key})
        }

        // Scramble the weighted intervals so mesh topology cannot lock the prefix to one
        // diagonal half of a grid. Use the same order for both sums and for both samplers.
        result.faces.sort(ref Face.compare)
        var area = 0.0_f64
        for face in result.faces
        {
            area += face.weight
        }

        // The shifted prefix assigns even sub-sample faces a share without independent rounding.
        let phase = cast(f64, Shading.mixBits(options.seed ^ 0x4CF5AD43_u32) >> 8) / Shading.ScatterUnit
        result.requested = Math.floor(area * options.density + phase)
        result.count     = cast(u32, Math.min(result.requested, cast(f64, options.maxInstances)))
        if not result.count
        {
            return result
        }

        var prefix   = 0.0_f64
        var kept     = 0_u64
        var previous = 0_u32
        var lastKey  = 0_u64
        var ordinal  = 0_u32
        for face, index in result.faces
        {
            if face.key != lastKey
            {
                lastKey = face.key
                ordinal = 0
            }

            let seed = Shading.mixBits(cast(u32, face.key >> 32) ^ cast(u32, face.key & 0xFFFF_FFFF_u64) ^ ordinal)
            ordinal += 1
            prefix  += face.weight
            let end = cast(u32,
                           Math.min(Math.floor(prefix / area * result.count + phase),
                                    cast(f64, result.count)))
            if end == previous
            {
                continue
            }

            result.faces[kept] = result.faces[index]
            result.spans.add({end, seed})
            previous = end
            kept     += 1
        }

        result.faces.resize(kept)
        return result
    }

    mtd appendSamples(palette: *const Palette, nodes: [..] Node, count: u32, samples: [..] const Shading.U32x4)
    {
        var available = count
        while available
        {
            let span      = .spans[.nextFace]
            let face      = ref .faces[.nextFace]
            let origin    = .nextFace == 0 ? 0_u32 : .spans[.nextFace - 1].end
            let length    = Math.min(available, span.end - .nextSample)
            let alignment = palette.aligns ? Quaternion.fromToRotation(Vector3.UnitY, face.normal) : Quaternion.Identity
            for i in length
            {
                let offset = cast(u32, i)
                let sample = not samples.count ? Shading.scatterSample(.nextSample - origin + offset, span.seed) :
                             samples[count - available + offset]
                let prototypeIndex = palette.choose(sample.z)
                let prototype      = ref palette.prototypes[prototypeIndex]
                let position       = face.apex + face.edgeB * (sample.x * UnitScale) + face.edgeC * (sample.y * UnitScale)
                let scale          = Math.lerp(prototype.minScale, prototype.maxScale, sample.w * UnitScale)
                var rotation       = Quaternion.Identity
                if prototype.randomYaw
                {
                    let yawPhase  = Shading.mixBits(sample.w ^ span.seed) >> 8
                    let halfAngle = cast(f32, yawPhase) * (UnitScale * ConstF32.Pi)
                    rotation = {0, Math.sin(halfAngle), 0, Math.cos(halfAngle)}
                }

                if prototype.alignToNormal
                {
                    rotation = alignment.multiply(rotation)
                }

                nodes[prototypeIndex].instances.add({position, rotation, Vector3.One * scale})
            }

            available   -= length
            .nextSample += length
            if .nextSample == span.end
            {
                .nextFace += 1
            }
        }
    }

    private const WorkgroupSize = 64_u32
    private const BatchSamples  = 262_144_u32     // Four MiB of output; below Vulkan's required group limit.
    private const Shaders       = ShaderSources{
        compute: #run swagShader("sampleScatter", "scatter.sample.swg", #include("shaders/sample.swg")),
        name: "scatter.sample.comp"}

    mtd sampleOnDevice(device: IDevice, palette: *const Palette, nodes: [..] Node, profile: *Profile, measure: bool) fail
    {
        var clock: Time.Stopwatch
        if measure
        {
            clock.restart()
        }

        let features    = device.features()
        let spanBytes   = .spans.count * #sizeof(Shading.ScatterSpan)
        let sampleBytes = #sizeof(Shading.U32x4)
        if not features.compute or
           not features.storageBuffers or
           features.maxStorageBufferBytes < sampleBytes or
           spanBytes > features.maxStorageBufferBytes
        {
            fail BadParameterError{"Scatter samples exceed the device compute or storage limits"}
        }

        let batch       = cast(u32, Math.min(Math.min(.count, BatchSamples), features.maxStorageBufferBytes / sampleBytes))
        let outputBytes = batch * sampleBytes
        let bytes       = Swag.makeSlice(cast([*] const u8, unwrap .spans.buffer), spanBytes)
        let source      = try device.createBuffer({size: spanBytes, usage: .Storage}, bytes)
        defer device.destroyBuffer(source)
        let sourceEntry = try device.createBufferDescriptor(source, 0, spanBytes)
        defer device.destroyDescriptor(sourceEntry)
        let output = try device.createBuffer({size: outputBytes, usage: .Storage | .CopySource}, [])
        defer device.destroyBuffer(output)
        let outputEntry = try device.createBufferDescriptor(output, 0, outputBytes)
        defer device.destroyDescriptor(outputEntry)
        let readback = try device.createBuffer({size: outputBytes, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)
        let pipeline = try device.createComputePipeline({shaders: Shaders, pushConstantBytes: #sizeof(Shading.ScatterPush)})
        defer device.destroyPipeline(pipeline)

        profile.timed = measure and features.timestamps
        let queries = profile.timed ? try device.createQueryPool(2) : QueryPoolHandle{}
        defer device.destroyQueryPool(queries)
        if measure
        {
            profile.prepareDeviceUs = clock.elapsedMicroseconds()
            profile.uploadedBytes   = spanBytes
            profile.readbackBytes   = .count * sampleBytes
        }

        while .nextSample < .count
        {
            let count  = Math.min(batch, .count - .nextSample)
            let length = count * sampleBytes
            let push   = Shading.ScatterPush{sourceEntry.index, outputEntry.index, cast(u32, .spans.count), .nextSample, count}
            var commands: CommandList
            let before = .nextSample == 0 ? ResourceState.AnyRead : ResourceState.CopySource
            commands.barrier(Barrier.ofBuffer(output, before, .ShaderWrite))
            commands.setPipeline(pipeline)
            commands.setPushConstants(push)
            if profile.timed
            {
                commands.resetQueries(queries, 0, 2)
                commands.writeTimestamp(queries, 0)
            }

            commands.dispatch((count + WorkgroupSize - 1) / WorkgroupSize)
            if profile.timed
            {
                commands.writeTimestamp(queries, 1)
            }

            commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
            commands.copyBuffer(output, 0, readback, 0, length)

            let lists: [1] *const CommandList = [ref commands]
            if measure
            {
                clock.restart()
            }

            let ticket = try device.submit({lists: lists})
            if measure
            {
                profile.submitUs += clock.elapsedMicroseconds()
                clock.restart()
            }

            try device.wait(ticket)
            profile.dispatches += 1
            if measure
            {
                profile.waitUs += clock.elapsedMicroseconds()
            }

            if profile.timed
            {
                var times: [2] u64
                try device.readTimestamps(queries, 0, times)
                if times[1] >= times[0]
                {
                    profile.sampleNanoseconds += times[1] - times[0]
                }
                else
                {
                    profile.timed = false
                    profile.sampleNanoseconds = 0
                }
            }

            if measure
            {
                clock.restart()
            }

            try device.invalidateBuffer(readback, 0, length)
            let mapped  = try device.mapBuffer(readback)
            let samples = Swag.makeSlice(cast([*] const Shading.U32x4, mapped.buffer), count)
            if measure
            {
                profile.readbackUs += clock.elapsedMicroseconds()
                clock.restart()
            }

            .appendSamples(palette, nodes, count, samples)
            if measure
            {
                profile.transformUs += clock.elapsedMicroseconds()
            }
        }
    }
}
