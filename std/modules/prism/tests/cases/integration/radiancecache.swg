#global private

using Core

struct CacheStep
{
    table:  u32
    cells:  u32     // Buffer table entry of the result.
    volume: u32     // Buffer table entry of the constants of the probes.
    light:  f32     // Radiance every lane publishes, negative to look the cell up instead.
}

struct CacheFixture
{
    gpu:       IDevice
    cache:     BufferHandle
    result:    BufferHandle
    pipeline:  PipelineHandle
    constants: CacheStep
    frame:     u32
    edit:      u32     // Frame of the last edit of the lighting.
}

impl CacheFixture
{
    const Stage = #run testStage("stepCache", """
        struct CachePush
        {
            table:  u32
            cells:  u32
            volume: u32
            light:  f32
        }

        #[Swag.Shader(.Compute), Swag.Workgroup(64)]
        func stepCache(push: CachePush)
        {
            const Cell: S32x3 = [3, -2, 5]
            let field = ProbeField{volume: push.volume}
            let isHit = push.light >= 0
            radianceCachePublish(ref field, push.table, {isHit, Cell, splat3(Swag.max(push.light, 0))})
            if not isHit and Swag.Gpu.localInvocationIndex() == 0
            {
                writableAt!{F32x4}(push.cells)[0] = radianceCacheLookup(ref field, push.table, Cell)
            }
        }

        """, files: [SwagProbes, SwagRadianceCache])

    // Compiles the shipped cache functions over an empty table.
    func open(gpu: IDevice)->CacheFixture
    {
        var zeros: Array!{u8}
        zeros.resize(cast(u64, RadianceCache.Capacity) * RadianceCache.EntryBytes)
        var result = CacheFixture{gpu: gpu}
        result.cache           = expect gpu.createBuffer({size: zeros.count, usage: .Storage}, zeros.toSlice())
        result.result          = expect gpu.createBuffer({size: 16, usage: .Storage | .CopySource}, [])
        result.constants.table = (expect gpu.createBufferDescriptor(result.cache, 0, 0)).index
        result.constants.cells = (expect gpu.createBufferDescriptor(result.result, 0, 0)).index

        result.pipeline = expect gpu.createComputePipeline({shaders: {compute: Stage, name: "test.radianceCache"},
                                                            pushConstantBytes: cast(u32, #sizeof(CacheStep))})
        return result
    }

    // Runs one group of 64 lanes that publish `light`, or look the cell up when it is negative.
    mtd run(light: f32)
    {
        var volume: Shading.ProbeConstants
        volume.rays.w   = .frame
        volume.params.w = cast #bit (f32, .edit)
        let buffer = expect .gpu.createBuffer({size: #sizeof(volume), usage: .Storage}, Swag.makeSlice(cast([*] const u8, ref volume), #sizeof(volume)))
        defer .gpu.destroyBuffer(buffer)
        let entry = expect .gpu.createBufferDescriptor(buffer, 0, 0)
        defer .gpu.destroyDescriptor(entry)
        .constants.volume = entry.index
        .constants.light  = light
        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(.cache, .ShaderWrite, .ShaderWrite))
        commands.setPipeline(.pipeline)
        commands.setPushConstants(.constants)
        commands.dispatch(1)
        commands.barrier(Barrier.ofBuffer(.result, .ShaderWrite, .AnyRead))
        discard expect submitList(.gpu, ref commands)
    }

    // Returns the mean radiance of the cell, then one when the cache holds it.
    mtd lookup()->Array!{f32}
    {
        .run(-1)
        return readFloats(.gpu, .result, 0, 4)
    }

    mtd close()
    {
        .gpu.destroyPipeline(.pipeline)
        .gpu.destroyBuffer(.result)
        .gpu.destroyBuffer(.cache)
    }
}

// Light gathered before an edit of the lighting must not answer a later lookup.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageBuffers
    {
        reportSkippedCase()
        return
    }

    var fixture = CacheFixture.open(gpu)
    defer fixture.close()
    fixture.frame = 10
    fixture.edit  = 5
    fixture.run(2)
    fixture.frame = 12
    let kept = fixture.lookup()
    Swag.require(kept[3] == 1 and kept[0] == 2, "the cache must keep the light of the current lighting")

    fixture.edit = 11
    let edited = fixture.lookup()
    Swag.require(edited[3] == 0, "an edit must expire the light gathered before it")
}

// Samples below half a fixed-point step keep their mean, and bright ones stay exact.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageBuffers
    {
        reportSkippedCase()
        return
    }

    for light in [0.001_f32, 48.0_f32]
    {
        var fixture = CacheFixture.open(gpu)
        defer fixture.close()
        for frame in 32
        {
            fixture.frame = cast(u32, frame) + 1
            fixture.run(light)
        }

        let mean = fixture.lookup()
        Swag.require(mean[3] == 1)
        for channel in 3
        {
            Swag.require(Math.abs(mean[channel] - light) <= light * 0.2, "the cache lost the mean of its samples")
        }
    }
}
