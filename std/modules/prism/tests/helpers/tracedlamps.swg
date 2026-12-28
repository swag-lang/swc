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

        var cursor = push.scene.lampsAt(push.params.x)
        var random = TraceRandom.of([pixel, 0], 0, 0)
        var candidates: u32
        while candidates <= count
        {
            let draw = cursor.draw(place, ref random)
            if draw.index == TraceNone
            {
                break
            }

            let light = query.w == 0 ? push.scene.lamp!{false}(draw.index, place).radiance :
                                       push.scene.lamp!{true}(draw.index, place).radiance
            actual += light * draw.inverseProbability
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
    let bytes = queryLampResults(gpu, pipeline, lamps.toSlice(), points, bounds.index)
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

private func queryLampResults(gpu: IDevice, pipeline: PipelineHandle, lamps: [..] const TracedLight, points: [..] const Vector4, bounds: u32, samples = 0_u32)->Array!{u8}
{
    var frameBuffer, lampBuffer, pointBuffer: ElementArray
    defer
    {
        frameBuffer.release(gpu)
        lampBuffer.release(gpu)
        pointBuffer.release(gpu)
    }

    let frame = TraceFrame{counts: [0, cast(u32, lamps.count), 1, 0], punctualBounds: bounds}
    expect frameBuffer.write(gpu, elementsOf([frame]))
    expect lampBuffer.write(gpu, elementsOf(lamps))
    expect pointBuffer.write(gpu, points)
    let output = expect gpu.createTexture({width: cast(u32, points.count), height: 1, format: .Rgba32Float, storage: true}, [])
    defer gpu.destroyTexture(output)
    let destination = expect gpu.createStorageTextureDescriptor(output, 0)
    defer gpu.destroyDescriptor(destination)

    var push: TestTracePush
    push.scene.world.w  = frameBuffer.descriptor.index
    push.scene.lights.z = lampBuffer.descriptor.index
    push.tables = [pointBuffer.descriptor.index, destination.index, 0, 0]
    push.params.x = samples

    var commands: CommandList
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(push)
    commands.dispatch(cast(u32, points.count / 8))
    commands.barrier(Barrier.ofTexture(output, .ShaderWrite, .ShaderRead))
    discard expect submitList(gpu, ref commands)

    var bytes: Array!{u8}
    expect gpu.readTextureBytes({texture: output}, ref bytes)
    return bytes
}

func checkSampledLamps(gpu: IDevice, pipeline: PipelineHandle)
{
    const Unbounded = 65_u32
    const Samples   = 7_u32
    const Repeats   = 512_u32
    var lights: Array!{TracedLight}
    lights.add({kind: LampDirectional, direction: {0, -1, 0}, radiance: {0, 2, 0}})
    let kind = cast(u32, LightKind.Point)
    lights.add({position: {0, 1, 0}, range: 2, kind: kind, radiance: {0, 0, 3}})
    for i in Unbounded
    {
        let distance = 2 + cast(f32, i) * 0.125
        lights.add({position: {0, distance, 0}, kind: kind, radiance: {distance * distance * cast(f32, 1 + i % 5), 0, 0}})
    }

    var points: [Repeats] Vector4
    var bounds: TracedLightBounds
    defer bounds.data.release(gpu)
    for withTree in 2
    {
        if withTree != 0
        {
            for i in TracedLightBounds.MinBoundedLights
            {
                lights.add({position: {100 + cast(f32, i) * 4, 2, 0}, range: 1, kind: kind, radiance: {0, 0, 1}})
            }
        }

        expect bounds.prepare(gpu, lights.toSlice(), 1)
        let exact = queryLampResults(gpu, pipeline, lights.toSlice(), points[0 until 8], bounds.index)
        let base  = cast([*] const F32x4, exact.toSlice().buffer)[0]
        Swag.require(base.x == 0 and base.y == 0 and base.z == 0 and base.w == Unbounded + 2)

        let bytes = queryLampResults(gpu, pipeline, lights.toSlice(), points, bounds.index, Samples)
        let values = Swag.makeSlice(cast([*] const F32x4, bytes.toSlice().buffer), Repeats)
        var sum, largest: f32
        for value in values
        {
            Swag.require(value.w == Samples + 2 and value.y == 0 and value.z == 0,
                         "the sample budget changed directional or finite lights")
            sum += value.x
            largest = Math.max(largest, Math.abs(value.x))
        }

        let mean = sum / Repeats
        Swag.require(Math.abs(mean) < 2 and largest > 20, "the sample weights should recover the exhaustive mean across different draws")
        Console.printf("% unbounded lamps, % candidates including finite and directional, mean error % of 195\n", Unbounded, Samples + 2, mean)
    }
}
