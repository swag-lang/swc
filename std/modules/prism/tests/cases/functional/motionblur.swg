#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const Width  = 113_u32
const Height = 65_u32

func shutterQuad(bounds: Vector4, depth: f32, material: u32)->Mesh
{
    var primitive = Primitive{material: material}
    primitive.positions.add([Vector3{bounds.x, bounds.y, depth}, {bounds.z, bounds.y, depth}, {bounds.z, bounds.w, depth}, {bounds.x, bounds.w, depth}])
    for _ in 4
    {
        primitive.normals.add({0, 0, 1})
    }

    primitive.indices.add([0_u32, 1, 2, 0, 2, 3])
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    return mesh
}

func shutterScene()->Scene
{
    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 0.3, 0.1, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {0, 0.15, 0.9, 1}, unlit: true})
    scene.meshes.add(shutterQuad({-0.045, -0.2, 0.045, 0.2}, 0, 0))
    scene.meshes.add(shutterQuad({0.075, -0.22, 0.16, 0.22}, 0.2, 1))
    scene.nodes.add(Node{mesh: 0})
    scene.nodes.add(Node{mesh: 1})
    scene.roots.add([0_u32, 1])
    return scene
}

// Motion alone asks for velocities. A moving card sweeps into the stationary background,
// while a closer stationary card stays opaque and stopped frames stay sharp.
#test
{
    let camera = OrbitCamera{}
    var scene  = shutterScene()
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu:   IDevice = device
    var world: RenderWorld
    world.extract(ref scene)
    let moving   = world.instanceOf(0)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 16, brdfTableSamples: 32, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(display)

    // The first frame draws the motion buffers and has no shutter interval yet.
    renderer.settings.motionBlur = {enabled: true, shutterAngle: 270}
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let sharp = expect Prism.readTarget(gpu, display)
    Swag.require(sharp.pixelColor(56, 32).r > 140 and sharp.pixelColor(48, 32).r == 0)

    world.setTransform(moving, Matrix4x4.createTranslation({-0.3, 0, 0}))
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    world.setTransform(moving, Matrix4x4.createIdentity())
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let blurred = expect Prism.readTarget(gpu, display)
    Swag.require(blurred.pixelColor(48, 32).r > 24, "the moving card extends over the background")
    Swag.require(blurred.pixelColor(56, 32).r < sharp.pixelColor(56, 32).r, "the shutter integrates across the moving card")
    Swag.require(blurred.pixelColor(65, 32) == sharp.pixelColor(65, 32), "a stationary nearer card keeps its color")

    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let stopped = expect Prism.readTarget(gpu, display)
    Swag.require(sharp.pixels.toSlice() == stopped.pixels.toSlice(), "stationary frames bypass reconstruction")
}

// A fast card at a 4K output width must reach stationary receivers three tiles away.
#test
{
    const WideWidth = 3840_u32
    let camera = OrbitCamera{}
    var scene  = shutterScene()
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu:   IDevice = device
    var world: RenderWorld
    world.extract(ref scene)
    let moving   = world.instanceOf(0)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 16, brdfTableSamples: 32, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.motionBlur = {enabled: true, shutterAngle: 180}
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: WideWidth, height: Height})
    defer gpu.destroyTarget(display)

    let pixelsToWorld = 2 * camera.halfHeightAt(camera.distance) / cast(f32, Height)
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    world.setTransform(moving, Matrix4x4.createTranslation({-192 * pixelsToWorld, 0, 0}))
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    world.setTransform(moving, Matrix4x4.createIdentity())
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let blurred = expect Prism.readTarget(gpu, display)
    Swag.require(blurred.pixelColor(WideWidth / 2 - 36, Height / 2).r > 10, "the shutter reaches beyond the near tiles")
    Swag.require(blurred.pixelColor(WideWidth / 2 - 56, Height / 2).r == 0, "the shutter has finite support")

    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let stopped = expect Prism.readTarget(gpu, display)
    Swag.require(stopped.pixelColor(WideWidth / 2 - 36, Height / 2).r == 0, "the trail clears when the card stops")
}

// Even after the reconstruction reaches its tap cap, a thin emitter covers
// the whole shutter path instead of appearing as separated copies.
#test
{
    const WideWidth = 3840_u32
    let camera = OrbitCamera{distance: 4, sceneRadius: 4}
    let pixel = 2 * camera.halfHeightAt(camera.distance) / cast(f32, Height)
    var scene: Scene
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, emissive: {0.92, 0, 0}, visibleEmissionOnly: true})
    scene.meshes.add(shutterQuad(Vector4{-0.68, -22, 0.68, 22} * pixel, 0, 0))
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var world: RenderWorld
    world.extract(ref scene)
    let moving = world.instanceOf(0)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.motionBlur = {enabled: true, shutterAngle: 180}
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: WideWidth, height: Height})
    defer gpu.destroyTarget(target)

    let clear = Vector4{0, 0, 0, 1}
    world.setTransform(moving, Matrix4x4.createTranslation({-192 * pixel, 0, 0}))
    expect renderer.render(ref world, camera, target, clear)
    world.setTransform(moving, Matrix4x4.createIdentity())
    expect renderer.render(ref world, camera, target, clear)
    let blurred = expect Prism.readTarget(gpu, target)
    var covered = 0_u32
    for x in WideWidth / 2 - 40 until WideWidth / 2 - 6
    {
        var red = 0_u32
        for y in 16_u32 until 48
        {
            red += blurred.pixelColor(x, y).r
        }

        covered += cast(u32, red >= 32)
    }

    Swag.require(covered >= 31, "the shutter leaves periodic holes in the emitter trail")
}

// A faster perpendicular card should not remove the other card's sweep from the crossing.
#test
{
    const CrossWidth  = 256_u32
    const CrossHeight = 144_u32
    let camera = OrbitCamera{distance: 4, sceneRadius: 4}
    let pixel  = 2 * camera.halfHeightAt(camera.distance) / cast(f32, CrossHeight)
    var scene: Scene
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, emissive: {0.88, 0.34, 0.057}, visibleEmissionOnly: true})
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, emissive: {0.074, 0.66, 0.81}, visibleEmissionOnly: true})
    scene.meshes.add(shutterQuad(Vector4{-9.4, -26, 1.4, 26} * pixel, 0, 0))
    scene.meshes.add(shutterQuad(Vector4{-45, -9.4, 45, 1.4} * pixel, 0.011, 1))
    scene.nodes.add([Node{mesh: 0}, {mesh: 1}])
    scene.roots.add([0_u32, 1])

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu:   IDevice = device
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.motionBlur = {enabled: true, shutterAngle: 180}
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: CrossWidth, height: CrossHeight})
    defer gpu.destroyTarget(display)
    let amber = world.instanceOf(0)
    let cyan  = world.instanceOf(1)
    let clear = Vector4{0.003, 0.007, 0.012, 1}
    expect renderer.render(ref world, camera, display, clear)
    world.setTransform(amber, Matrix4x4.createTranslation({-66 * pixel, 0, 0}))
    world.setTransform(cyan, Matrix4x4.createTranslation({0, 84 * pixel, 0}))
    expect renderer.render(ref world, camera, display, clear)
    world.setTransform(amber, Matrix4x4.createIdentity())
    world.setTransform(cyan, Matrix4x4.createIdentity())
    expect renderer.render(ref world, camera, display, clear)
    let crossing = expect Prism.readTarget(gpu, display)
    let sample   = crossing.pixelColor(CrossWidth / 2 - 13, CrossHeight / 2 - 12)
    Swag.require(sample.r > 75 and sample.g > 85, "the shutter carries both motions through the crossing")
}
