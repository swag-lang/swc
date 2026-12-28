#global internal

using Core, Core.Math, Prism.Shading

private const LampQuerySource = """
    struct LampQueryPush
    {
        scene: TraceScene
        tables: U32x4
        params: U32x4
    }

    #[Swag.Shader(.Compute), Swag.Workgroup(8)]
    func compareLampQuery(push: LampQueryPush)
    {
        let pixel = Swag.Gpu.globalInvocationId().x
        let query = bufferAt!{F32x4}(push.tables.x)[pixel]
        let place = query.xyz
        var expected, actual: F32x3
        let count = push.scene.frame().counts.y
        for index in count
        {
            expected += query.w == 0 ? push.scene.lamp!{false}(index, place).radiance :
                                       push.scene.lamp!{true}(index, place).radiance
        }

        var cursor = push.scene.lampsAt()
        var candidates: u32
        while candidates <= count
        {
            let index = cursor.next(place)
            if index == TraceNone
            {
                break
            }

            actual += query.w == 0 ? push.scene.lamp!{false}(index, place).radiance :
                                     push.scene.lamp!{true}(index, place).radiance
            candidates += 1
        }

        Swag.Gpu.store(imageAt!{.Rgba32F}(push.tables.y), [cast(s32, pixel), 0], withAlpha(actual - expected, cast(f32, candidates)))
    }
    """

func lampsOf(count: u32)->Array!{TracedLight}
{
    var result: #returntype
    result.add({kind: LampDirectional, direction: {0, -1, 0}, radiance: {0.1, 0.2, 0.3}})
    result.add({kind: cast(u32, LightKind.Point), position: {0, 3, 18}, radiance: {0.2, 0.1, 0.3}})
    for index in count
    {
        let x = cast(f32, index % 100) * 4
        let z = cast(f32, index / 100) * 4 + 20
        let kind = index % 3 == 0 ? LightKind.Point : index % 3 == 1 ? LightKind.Spot : LightKind.Rect
        var light = TracedLight.from(RenderLight.from({kind: kind, range: 6, intensity: 1,
                                                        indirectScale: 2, bakedShadowKey: 41}))
        light.position  = {x, 2, z}
        light.direction = {0, -1, 0}
        result.add(light)
    }

    return result
}

func lampQueryPipeline(gpu: IDevice)->PipelineHandle fail
{
    const Compute = #run testStage("compareLampQuery", LampQuerySource, [], [SwagScreenSpace, SwagProbes, SwagRadianceCache, SwagReflections,
                                                                           RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights])
    return try gpu.createComputePipeline({shaders: {compute: Compute, name: "test.lampQuery"},
                                          pushConstantBytes: cast(u32, #sizeof(TestTracePush))})
}

func checkLampQuery(gpu: IDevice, pipeline: PipelineHandle, count: u32)
{
    var lamps = lampsOf(count)
    lamps[2].position.x += 1
    let points: [8] Vector4 = [{0, 0, 20, 0}, {2, 0, 20, 1}, {5.999, 0, 24, 0}, {6.001, 0, 24, 1},
                               {-2, 1, 21, 0}, {395, 0, 20, 1}, {400, 0, 389, 0}, {10, 0, -5, 1}]
    var bounds: TracedLightBounds
    defer bounds.data.release(gpu)
    expect bounds.prepare(gpu, lamps.toSlice(), 1)
    Swag.require((bounds.index != 0) == (count >= TracedLightBounds.MinBoundedLights))

    var frameBuffer, lampBuffer, pointBuffer: ElementArray
    defer
    {
        frameBuffer.release(gpu)
        lampBuffer.release(gpu)
        pointBuffer.release(gpu)
    }

    let frame = TraceFrame{counts: [0, cast(u32, lamps.count), 1, 0], punctualBounds: bounds.index}
    expect frameBuffer.write(gpu, elementsOf([frame]))
    expect lampBuffer.write(gpu, elementsOf(lamps.toSlice()))
    expect pointBuffer.write(gpu, points)
    let output = expect gpu.createTexture({width: 8, height: 1, format: .Rgba32Float, storage: true}, [])
    defer gpu.destroyTexture(output)
    let destination = expect gpu.createStorageTextureDescriptor(output, 0)
    defer gpu.destroyDescriptor(destination)

    var push: TestTracePush
    push.scene.world.w  = frameBuffer.descriptor.index
    push.scene.lights.z = lampBuffer.descriptor.index
    push.tables = [pointBuffer.descriptor.index, destination.index, 0, 0]

    var commands: CommandList
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(push)
    commands.dispatch(1)
    commands.barrier(Barrier.ofTexture(output, .ShaderWrite, .ShaderRead))
    discard expect submitList(gpu, ref commands)

    var bytes: Array!{u8}
    expect gpu.readTextureBytes({texture: output}, ref bytes)
    let values = Swag.makeSlice(cast([*] const F32x4, bytes.toSlice().buffer), points.count)
    var most = 0_f32
    for value in values
    {
        Swag.require(Swag.vecAll(Swag.abs(value.xyz) < 1e-5), "the hierarchy changed the sum of the lamps")
        Swag.require(value.w >= 2 and value.w <= 32, "the local lamp query has an unexpected candidate count")
        most = Math.max(most, value.w)
    }

    Console.printf("% lamps: % candidate records at most, % bytes of light bounds\n", lamps.count, most, bounds.data.count * #sizeof(Vector4))
}
