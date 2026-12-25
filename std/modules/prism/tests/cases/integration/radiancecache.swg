#global private

using Core

struct CacheStep
{
    table: u32
    cells: u32     // Buffer table entry of the result.
    frame: u32
    edit:  u32     // Frame of the last edit of the lighting.
    light: f32     // Radiance every lane publishes, negative to look the cell up instead.
}

struct CacheFixture
{
    gpu:       IDevice
    cache:     BufferHandle
    result:    BufferHandle
    pipeline:  PipelineHandle
    constants: CacheStep
}

impl CacheFixture
{
    const Source = #include("../../../src/lighting/shaders/radiancecache.glsl")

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

        var shader = String.from("""
            #version 450
            layout(push_constant) uniform Step { uint table; uint cells; uint frame; uint edit; float light; } pc;
            layout(local_size_x = 64) in;
            uvec4 probeVolumeTexel(uint index)
            {
                return index == 1u || index == 4u ? uvec4(0u, 0u, 0u, index == 1u ? pc.frame : pc.edit) : uvec4(0u);
            }

            """)
        shader += cast(string, Source)
        shader += """

            PRISM_BUFFER(CacheResults) { vec4 texels[]; } PRISM_BUFFER_INSTANCE(cacheResults);
            void main()
            {
                cacheCell  = ivec3(3, -2, 5);
                cacheHit   = pc.light >= 0.0;
                cacheLight = vec3(max(pc.light, 0.0));
                radianceCachePublish(pc.table);
                if (cacheHit || gl_LocalInvocationIndex != 0u)
                    return;
                vec3 light = vec3(0.0);
                bool found = radianceCacheLookup(pc.table, cacheCell, light);
                prismBuffer(cacheResults, pc.cells).texels[0] = vec4(light, found ? 1.0 : 0.0);
            }
            """
        result.pipeline = expect gpu.createComputePipeline({shaders: {glslCompute: shader, name: "test.radianceCache"},
                                                            pushConstantBytes: cast(u32, #sizeof(CacheStep))})
        return result
    }

    // Runs one group of 64 lanes that publish `light`, or look the cell up when it is negative.
    mtd run(light: f32)
    {
        .constants.light = light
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
    fixture.constants.frame = 10
    fixture.constants.edit  = 5
    fixture.run(2)
    fixture.constants.frame = 12
    let kept = fixture.lookup()
    Swag.require(kept[3] == 1 and kept[0] == 2, "the cache must keep the light of the current lighting")

    fixture.constants.edit = 11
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
            fixture.constants.frame = cast(u32, frame) + 1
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
