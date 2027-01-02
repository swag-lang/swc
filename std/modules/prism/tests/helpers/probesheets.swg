#global internal

using Core, Core.Math

private func probeSheetStage(mode: Shading.TraceMode)->string
{
    let probe = swagFile("probetrace.swg", #include("../../src/lighting/shaders/probetrace.swg"))
    let core  = swagFile("probecommon.swg", #include("../../src/lighting/shaders/probecommon.swg"))
    let files = [SwagCommon, SwagScreenSpace, SwagProbes, core, SwagRadianceCache, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights, probe]
    var stage = swagStage("sampleSheets", files, [cast(u64, mode)])
    stage += """

        impl ProbeTracer
        {
            mtd sampleSheetsCase(lane: u32)->F32x3
                => .shareTo([cast(f32, lane) * 3, 0, 2], [0, 0, -1], 3, NoSheet, lane == 5)
        }

        #[Swag.Shader.Compute(8)]
        func sampleSheets!{Mode: TraceMode}(push: ProbeTracePush)
        {
            var tracer = ProbeTracer!{Mode}.of(ref push)
            let lane   = Swag.Shader.localInvocationId().x
            if lane == 0
            {
                discard tracer.sampleSheetsCase(3)
            }
            let tint   = tracer.sampleSheetsCase(lane)
            writableAt!{F32x4}(push.rays)[lane] = [tint.x, tint.y, tint.z, 1]
        }

        """
    return kept(stage)
}

private func sheetScene()->Scene
{
    var result: Scene
    result.materials.add(Material{metallic: 0, diffuseTransmission: {1, {0.8, 0.6, 0.1}}})
    result.materials.add(Material{metallic: 0, diffuseTransmission: {1, {0.2, 0.5, 0.9}}})
    result.materials.add(Material{metallic: 0})
    var red    = primitiveOf(0)
    var blue   = primitiveOf(1)
    var opaque = primitiveOf(2)
    func place(primitive: *Primitive, lane: u32, z: f32)
    {
        addQuad(primitive, {cast(f32, lane) * 3 - (lane == 7 ? 0.5 : 0.45), -0.5, z}, {1, 0, 0}, {0, 1, 0})
    }

    place(ref red, 1, 1)
    place(ref blue, 2, 1)
    place(ref red, 3, 1)
    place(ref blue, 3, 0)
    place(ref red, 4, 0)
    place(ref blue, 4, 1)
    place(ref red, 5, 1)
    place(ref red, 6, 1)
    place(ref opaque, 6, 0)
    place(ref red, 7, 1)
    place(ref red, 7, 0)
    var mesh: Mesh
    mesh.primitives.add(#move red)
    mesh.primitives.add(#move blue)
    mesh.primitives.add(#move opaque)
    result.meshes.add(#move mesh)
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// Tests the transmission of separate and stacked sheets, including shared triangle edges.
func requireProbeSheetTransmission(gpu: IDevice)
{
    var dark = expect Environment.neutral(gpu)
    dark.intensity = 0
    var renderer = expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    let scene = sheetScene()
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    var world: RenderWorld
    world.extract(ref scene)
    var rays: RayScene
    defer rays.release(gpu)
    expect rays.upload(gpu, ref scene, ref renderer)
    expect rays.prepareFrame(gpu, ref world, {}, ref dark, renderer.clampSampler, {}, {}, {})
    let hardware = gpu.features().rayQuery
    var native: RayTracingScene
    defer native.release(gpu)
    if hardware
    {
        expect native.build(gpu, ref rays)
        expect native.prepareFrame(gpu, ref rays)
    }
    expect rays.writeFrame(gpu, hardware ? native.frameTopAddress() : 0)
    Swag.require(rays.hasDiffuseSheets)

    let buffer = expect gpu.createBuffer({size: 8 * #sizeof(Shading.F32x4), usage: .Storage, memory: .Upload}, [])
    defer gpu.destroyBuffer(buffer)
    if hardware
    {
        var build: CommandList
        build.barriers([Barrier.ofBuffer(native.positions, .AnyRead, .AccelerationInput),
                        Barrier.ofBuffer(native.indices, .AnyRead, .AccelerationInput)])
        for bottom in native.bottoms where bottom.isValid()
        {
            build.barrier(Barrier.ofAccelerationStructure(bottom, .AccelerationRead, .AccelerationWrite))
            build.buildAccelerationStructure(bottom)
            build.barrier(Barrier.ofAccelerationStructure(bottom, .AccelerationWrite, .AccelerationRead))
        }
        build.barrier(Barrier.ofBuffer(native.instanceBuffer, .AnyRead, .AccelerationInput))
        build.barrier(Barrier.ofAccelerationStructure(native.top, .AccelerationRead, .AccelerationWrite))
        build.buildAccelerationStructure(native.top, native.placed)
        build.barrier(Barrier.ofAccelerationStructure(native.top, .AccelerationWrite, .AccelerationRead))
        expect gpu.wait(expect submitList(gpu, ref build))
    }
    let descriptor = expect gpu.createBufferDescriptor(buffer, 0, 0)
    defer gpu.destroyDescriptor(descriptor)
    const Software = #run probeSheetStage(.Sheets)
    const Hardware = #run probeSheetStage(.Sheets | .TopOnly)
    for query in [false, true] where not query or hardware
    {
        let pipeline = expect gpu.createComputePipeline({shaders: {compute: query ? Hardware : Software, name: "test.probeSheets"},
                                                         pushConstantBytes: #sizeof(Shading.ProbeTracePush)})
        defer gpu.destroyPipeline(pipeline)
        let constants = Shading.ProbeTracePush{scene: rays.tables(), rays: descriptor.index}
        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(buffer, .AnyRead, .ShaderWrite))
        commands.setPipeline(pipeline)
        commands.setPushConstants(constants)
        commands.dispatch(1)
        commands.barrier(Barrier.ofBuffer(buffer, .ShaderWrite, .AnyRead))
        expect gpu.wait(expect submitList(gpu, ref commands))
        let samples = readFloats(gpu, buffer, 0, 32)
        let values = cast([*] const Shading.F32x4, samples.toSlice().buffer)
        const Expected: [8] Shading.F32x3 = [[1, 1, 1], [0.8, 0.6, 0.1], [0.2, 0.5, 0.9], [0.16, 0.3, 0.09],
                                            [0.16, 0.3, 0.09], [0, 0, 0], [0, 0, 0], [0.64, 0.36, 0.01]]
        for value, lane in Expected
        {
            let seen = values[lane].xyz
            Swag.require(Swag.vecAll(Swag.abs(seen - value) < 1e-4),
                         Format.toString("ray query %, sheet case %, tint % % %", query, lane, seen.x, seen.y, seen.z))
        }
    }
}
