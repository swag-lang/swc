#global private

using Core

// Returns a stage that runs `body` with the push constants of the gather in `push`.
func gatherStage(body: string)->string
{
    const Head   = "#[Swag.Shader(.Compute), Swag.Workgroup(1)]\nfunc checkGather(push: GatherPush)\n{\n"
    let gather   = swagFile("gathersurface.swg", #include("../../../src/renderer/screenspace/shaders/gathersurface.swg"))
    let points   = swagFile("gatherpoint.swg", #include("../../../src/renderer/screenspace/shaders/gatherpoint.swg"))
    let probes   = swagFile("gatherprobe.swg", #include("../../../src/renderer/screenspace/shaders/gatherprobe.swg"))
    let files    = [SwagCommon, SwagScreenSpace, SwagProbes, probes, points, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights, gather]
    return stageOver("checkGather", files, String.join(Head, body, "\n}\n"))
}

func gatherSurfaceResult(stage: string, cacheBytes: u64)->Array!{f32}
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageBuffers
    {
        return {}
    }

    let cache = expect gpu.createBuffer({size: cacheBytes, usage: .Storage | .CopySource}, [])
    defer gpu.destroyBuffer(cache)
    let entry = expect gpu.createBufferDescriptor(cache, 0, 0)
    defer gpu.destroyDescriptor(entry)

    let pipeline = expect gpu.createComputePipeline({shaders: {compute: stage, name: "test.gatherSurface"},
                                                     pushConstantBytes: cast(u32, #sizeof(Shading.GatherPush))})
    defer gpu.destroyPipeline(pipeline)

    let constants = Shading.GatherPush{extra: [0, entry.index, 8, 0]}
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(cache, .AnyRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(constants)
    commands.dispatch(1)
    commands.barrier(Barrier.ofBuffer(cache, .ShaderWrite, .AnyRead))
    discard expect submitList(gpu, ref commands)

    return readFloats(gpu, cache, 2 * 16, 4)
}

// Only a cell admitted to the refresh queue advances its timestamp.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const CacheBytes = (131072 + 1 + 2 * 32768) * 16_u64
    let result = gatherSurfaceResult(#run gatherStage("""
        let cells    = Swag.Gpu.coherentBuffer!{U32x4}(TableSet, BufferTable, push.extra.y)
        let previous = (5_u32 << 8) | 9
        cells[0]           = [11, previous, 0, 0]
        cells[1]           = [12, previous, 0, 0]
        cells[GatherCells] = [GatherClaims - 1, 0, 0, 0]
        Swag.Gpu.memoryBarrier(.Buffer)

        let surface = TraceSurface{position: [1, 2, 3], normal: [0, 0, 1], geometric: [0, 0, 1]}
        for i in 2_u32
        {
            let slot = GatherSlot{i, cells[i]}
            push.claim(ref slot, 9, ref surface)
        }

        let admitted = push.claimed(GatherClaims - 1)
        let isQueued = admitted.index == 0 and admitted.key == 11
        let result: F32x4 = [isQueued ? 1.0_f32 : 0, cast(f32, push.age(cells[0].y)), cast(f32, push.age(cells[1].y)), cast(f32, cells[1].y & 255)]
        cells[2] = cast #bit (U32x4, result)
        """), CacheBytes)
    if result.count == 0
    {
        return
    }

    Swag.require(result[0] == 1 and result[1] == 0)
    Swag.require(result[2] == 3 and result[3] == 9, "an unqueued gather cell lost its refresh age")
}

// Screen hits already carry the diffuse reflectance. No specular weight
// means no extra Fresnel loss, including on a fully diffuse scene hit.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let result = gatherSurfaceResult(#run gatherStage("""
        var random  = TraceRandom.of([0, 0], 0, 0)
        var surface = TraceSurface{baseColor: [0.96, 0.48, 0.24], roughness: 0.5}
        let diffuse = surface.scatter(ref random)
        surface.specular = 1
        let full: F32x4 = withAlpha(diffuse, surface.scatter(ref random).x)
        writableAt!{F32x4}(push.extra.y)[2] = full
        """), 48)
    if result.count == 0
    {
        return
    }

    Swag.require(result[0] == 0.96_f32 and result[1] == 0.48_f32 and result[2] == 0.24_f32)
    Swag.require(Math.abs(result[3] - 0.96876) < 0.00001)
}

// At N.H = 1, D * pi * alpha squared must equal one, even at the
// minimum lobe width or when a normalized dot rounds one step high.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let result = gatherSurfaceResult(#run gatherStage("""
        let nh = cast #bit (f32, cast #bit (u32, 1.0_f32) + 1)
        let a  = traceAlpha(0)
        const B = 0.005_f32
        let result: F32x4 = [distributionGgx(a, 1) * (Pi * a * a), distributionGgx(a, nh) * (Pi * a * a),
                             ggxDistribution(1, B) * (Pi * B * B), ggxDistribution(nh, B) * (Pi * B * B)]
        writableAt!{F32x4}(push.extra.y)[2] = result
        """), 48)
    if result.count == 0
    {
        return
    }

    for peak in result
    {
        Swag.require(Math.abs(peak - 1) < 0.0001)
    }
}
