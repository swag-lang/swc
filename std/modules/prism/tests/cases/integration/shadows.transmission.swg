#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Each sheet casts onto the same ground point, outside the camera's view of the sheet itself.
func layeredShadowScene(sheets: u32, reverse, blocker: bool)->Scene
{
    var scene: #returntype
    scene.materials.add({baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    scene.materials.add({metallic: 0, diffuseTransmission: {factor: 0.5, color: {1, 0, 0}}})
    var receiver = primitiveOf(0)
    addQuad(ref receiver, {-4, 0, -4}, {0, 0, 8}, {8, 0, 0})
    var ground: Mesh
    ground.primitives.add(#move receiver)
    scene.meshes.add(#move ground)
    scene.nodes.add({mesh: 0})
    scene.roots.add(0)

    var sheet = primitiveOf(1)
    addQuad(ref sheet, {-0.45, 0, -0.45}, {0, 0, 0.9}, {0.9, 0, 0})
    var filter, solid: Mesh
    filter.primitives.add(sheet)
    sheet.material = 0
    solid.primitives.add(#move sheet)
    scene.meshes.add(#move filter)
    scene.meshes.add(#move solid)

    for i in sheets
    {
        let layer  = reverse ? sheets - i - 1 : i
        let offset = cast(f32, layer) * 0.35
        let mesh   = blocker and layer + 1 == sheets ? 2_u32 : 1_u32
        scene.roots.add(cast(u32, scene.nodes.count))
        scene.nodes.add({mesh: mesh, translation: {-offset, 1 + offset, 0}})
    }

    scene.lights.add({kind: .Directional, intensity: 1})
    scene.roots.add(cast(u32, scene.nodes.count))
    scene.nodes.add({light: 0, hasMatrix: true, matrix: lightAt({}, {1, -1, 0})})
    return scene
}

func sampleLayeredShadow(gpu: IDevice, virtual: bool, sheets: u32, reverse = false, blocker = false)->Vector3 fail
{
    let scene = layeredShadowScene(sheets, reverse, blocker)
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                            brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings = lightingSettings()
    renderer.settings.shadows.cascadeCount = 1
    renderer.settings.shadows.cascadeSize  = 256
    renderer.settings.shadows.virtual = {enabled: virtual, poolSize: 1024, fullPagesPerFrame: 64}
    try renderer.upload(ref scene)

    const Size = 33_u32
    let target = try gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {1, 0, 0}, distance: 5, pitch: Angle.fromDegrees(89), sceneRadius: 6}
    for _ in virtual ? 8 : 1
    {
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    if virtual
    {
        Swag.require(renderer.virtualShadowStats().primed == 1, "the receiver is still using cascades")
    }

    let image = try Prism.readTarget(gpu, target)
    let pixel = image.pixelColor(Size / 2, Size / 2).toLinear()
    return {pixel.x, pixel.y, pixel.z}
}

// Classic and virtual shadows multiply both layers. The bounded two-layer storage truncates
// a third sheet, while opaque depth still blocks the direct light.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    for virtual in [false, true]
    {
        let open = expect sampleLayeredShadow(gpu, virtual, 0)
        Swag.require(open.x > 0.1)
        let one = expect sampleLayeredShadow(gpu, virtual, 1)
        let two = expect sampleLayeredShadow(gpu, virtual, 2)
        let reversed = expect sampleLayeredShadow(gpu, virtual, 2, reverse: true)
        let three = expect sampleLayeredShadow(gpu, virtual, 3)
        let blocked = expect sampleLayeredShadow(gpu, virtual, 3, blocker: true)
        Console.printf("virtual=% red share one=%{f4} two=%{f4} three=%{f4}\n", virtual, one.x / open.x, two.x / open.x, three.x / open.x)
        Swag.require(Math.abs(one.x / open.x - 0.5) < 0.04, "one sheet does not transmit half the red light")
        Swag.require(Math.abs(two.x / open.x - 0.25) < 0.03, "two sheets do not multiply their red transmission")
        Swag.require(two.y < 0.01 and two.z < 0.01)
        Swag.require(Math.abs(reversed.x - two.x) < 0.01)
        Swag.require(Math.abs(three.x - two.x) < 0.01, "the two-layer shadow map changes with a third sheet")
        Swag.require(blocked.length() < 0.01, "opaque depth does not block the filtered light")
    }
}
