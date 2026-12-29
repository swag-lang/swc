#global private

using Core, Core.Math

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    checkWaterOpticalPaths(device)
    checkWaterPerspectiveExtinction(device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    checkWaterDielectric(device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    checkWaterDryOverlap(device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    checkWaterTranslatedCaustics(device)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    checkWaterReflectionEdge(device)
}

// A suspended beam hides the refracted source from a strip of otherwise flat bed.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    const Width  = 128_u32
    const Height = 96_u32
    let target   = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    let view = renderer.createView()
    defer renderer.destroyView(view)
    let sun = Vector3{0.8, 0.6, 0}
    let camera = OrbitCamera{target: {0, -2.04, 0}, distance: 9.5, pitch: Angle.fromDegrees(75),
                             halfHeight: 2.7, nearClip: 0.12, sceneRadius: 16}
    let water: [1] WaterSurface = [{halfSize: {4, 3}, waveHeight: 0, rippleStrength: 1.25, foam: 0,
                                    reflectionDistance: 0, absorption: {0.19, 0.087, 0.052}}]
    var settings = cpuRenderSettings()
    settings.shadows.enabled = false
    var request = RenderView{view, camera, target, settings, waterBodies: water, waterTime: 3.25}

    for samples in [1_u32, 4_u32]
    {
        request.settings.samples = samples
        var fields: [2] Pixel.Image
        for index in 2
        {
            var scene: Scene
            scene.materials.add({baseColor: {0.32, 0.43, 0.49, 1}, unlit: true})
            var floor = primitiveOf(0)
            addQuad(ref floor, {-4, -2.04, -3}, {0, 0, 6}, {8, 0, 0})
            if index != 0
            {
                addQuad(ref floor, {-0.33, -0.84, -1.52}, {0, 0, 3.04}, {0.66, 0, 0})
            }
            var parts: Array!{Primitive}
            parts.add(#move floor)
            placeMesh(ref scene, #move parts)
            expect renderer.upload(ref scene)
            var world: RenderWorld
            world.extract(ref scene)
            discard world.addLight({kind: .Directional, intensity: 3},
                                   Matrix4x4.createLookAt({}, -sun, {0, 1, 0}).inverted())
            expect renderer.renderViews(ref world, [request])
            let field = unwrap accessOf(ref renderer, "water caustics", "water projected caustics", .ColorTarget)
            fields[index] = expect Prism.readTexture(gpu, {field.texture})
        }

        var clear, blocked, control: f32
        for y in 17 until 31
        {
            for x in 23 until 25
            {
                clear   += Math.abs(texelAt(fields[0], x, y).x)
                blocked += Math.abs(texelAt(fields[1], x, y).x)
                control += Math.abs(texelAt(fields[1], x + 24, y).x - texelAt(fields[0], x + 24, y).x)
            }
        }
        Swag.require(clear > 0.2)
        Swag.check(blocked < 0.35 * clear,
                   Format.toString("the beam leaves % of the caustic contrast with % samples", blocked / clear, samples))
        Swag.check(control < 0.05, "unoccluded caustics must retain their contrast")
    }
    Swag.require(device.stats().stateMismatches == 0)
}
