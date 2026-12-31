#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Published reflections follow residency without reuploading the scene. The larger cube
// exercises restoration of a complete mip chain on the Vulkan device.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var scene: Scene
    var surface = primitiveOf(0)
    addQuad(ref surface, {-1, -1, 0}, {2, 0, 0}, {0, 2, 0})
    var mesh: Mesh
    mesh.primitives.add(#move surface)
    scene.meshes.add(#move mesh)
    scene.nodes.add({mesh: 0})
    scene.roots.add(0)
    scene.materials.add({baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0})

    var red   = ReflectionCube{size: 2, levels: 2, format: .Rgba8}
    var green = ReflectionCube{size: 1, format: .Rgba8}
    for _ in 6 * (4 + 1)
    {
        red.pixels.add([255_u8, 0, 0, 255])
    }

    for _ in 6
    {
        green.pixels.add([0_u8, 255, 0, 255])
    }

    scene.reflectionCubes.add(#move red)
    scene.reflectionCubes.add(#move green)
    let box = Bounds{min: {-2, -2, -2}, max: {2, 2, 2}}
    scene.reflectionCaptures.add([{cube: 0, influence: box}, {cube: 1, influence: box}])

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, brdfTableSize: 16, brdfTableSamples: 16})
    renderer.settings.environmentIntensity = 0
    renderer.settings.toneMapper           = .Clamp
    renderer.settings.exposure             = {0.5}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let camera = OrbitCamera{distance: 3, sceneRadius: 2, halfHeight: 1.15}
    let target = expect gpu.createTarget({width: 48, height: 32})
    defer gpu.destroyTarget(target)

    var colors: [4] Pixel.Color
    for budget, phase in [144_u64, 120, 0, 144]
    {
        renderer.setReflectionCaptureMemoryBudget(budget)
        for _ in 4
        {
            if not (expect renderer.serviceStreaming())
            {
                break
            }
        }

        Swag.require(renderer.reflectionCaptureTable.bytes == budget)
        expect renderer.render(ref world, camera, target, {})
        colors[phase] = (expect readTarget(gpu, target)).pixelColor(24, 16)
        Console.printf("% capture bytes: center RGB % % %\n", budget, colors[phase].r, colors[phase].g, colors[phase].b)
    }

    Swag.require(colors[0].r > 70 and colors[0].g > 70, "both cubes should light the overlap")
    Swag.require(colors[1].r >= colors[0].r and colors[1].g < 5, "the smaller budget should leave the red cube")
    Swag.require(colors[2].r < 5 and colors[2].g < 5, "the absent captures should leave the dark environment")
    Swag.require(colors[3].argb == colors[0].argb, "the streamed cubes should restore the original reflection")
    Swag.require(device.stats().stateMismatches == 0)
}
