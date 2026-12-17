#global private

using Core, Core.Math

const VirtualSize = 128_u32

// A ground under a sun, with a tall box near the camera, a low box beside it and a far tower, so
// that their shadows fall at several distances from the camera.
func virtualShadowScene()->Prism.Scene
{
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    addBoxNode(ref scene, {-12, -0.2, -12}, {12, 0, 12})
    addBoxNode(ref scene, {-0.5, 0, -0.5}, {0, 1.5, 0})
    addBoxNode(ref scene, {1.5, 0, 0.5}, {2, 0.6, 1})
    addBoxNode(ref scene, {-6, 0, -7}, {-5, 4, -6})
    scene.lights.add(Prism.Light{kind: .Directional, intensity: 2})
    var sun = Prism.Node{light: 0, hasMatrix: true}
    sun.matrix = Matrix4x4.createLookAt({0, 0, 0}, {0.5, -1, 0.3}, {0, 1, 0}).inverted()
    scene.nodes.add(#move sun)
    scene.roots.add(cast(u32, scene.nodes.count - 1))
    return scene
}

// Returns a renderer of `scene` with hard shadows, a single-sampled scene and linear output,
// without environment, sky or contact shadows, its directional shadows through virtual shadow
// maps with `virtual`, through cascades otherwise.
func virtualShadowRenderer(gpu: IDevice, scene: *const Prism.Scene, virtual: bool)->Prism.Renderer
{
    var result = expect Prism.Renderer.create(gpu, {quality: .Reference})
    result.settings.samples                   = 1
    result.settings.toneMapper                = .Clamp
    result.settings.environmentIntensity      = 0
    result.settings.solarSky.enabled          = false
    result.settings.contactShadows.enabled    = false
    result.settings.shadows.enabled           = true
    result.settings.shadows.softShadows       = false
    result.settings.shadows.virtual.enabled   = virtual
    result.settings.shadows.virtual.poolSize  = 2048
    expect result.upload(scene)
    return result
}

func virtualShadowCamera()->Prism.OrbitCamera
{
    var camera: Prism.OrbitCamera
    camera.target      = {0, 0, 0}
    camera.distance    = 6
    camera.sceneRadius = 16
    camera.orbit(Angle.fromDegrees(30), Angle.fromDegrees(35))
    return camera
}

// Returns the pixels of `a` and `b` whose channels differ by more than `tolerance`.
func differingPixels(a, b: Pixel.Image, tolerance: s32)->u32
{
    var result = 0_u32
    for y in a.height
    {
        for x in a.width
        {
            let p = a.pixelColor(cast(s32, x), cast(s32, y))
            let q = b.pixelColor(cast(s32, x), cast(s32, y))
            if Math.abs(cast(s32, p.r) - cast(s32, q.r)) > tolerance or
               Math.abs(cast(s32, p.g) - cast(s32, q.g)) > tolerance or
               Math.abs(cast(s32, p.b) - cast(s32, q.b)) > tolerance
            {
                result += 1
            }
        }
    }

    return result
}

// Renders frames of `world` through `camera` until the pages of the virtual shadow maps of
// `renderer` serve a frame that draws none, at most `limit`, and returns the frames it took.
func settleVirtualShadows(renderer: *Prism.Renderer, world: *Prism.RenderWorld, camera: Prism.OrbitCamera, target: TargetHandle, limit: u32)->u32
{
    for frame in limit
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        let stats = renderer.virtualShadowStats()
        if stats.primed != 0 and stats.drawn == 0
        {
            return cast(u32, frame + 1)
        }
    }

    return limit
}

// A sunlit scene shadows its ground through the pages of a virtual shadow map once the depth of a
// frame marked them: the first frame keeps the cascades, a later one draws the pages it marked,
// and a static frame after it draws none, every page cached. The image matches the cascades but
// along the shadow edges, which the finer pages draw sharper, and over the lit ground, whose
// pages at several levels shadow none of it, the same.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or not gpu.features().sampledDepth
    {
        Console.printf("virtual shadows: no compute or sampled depth, nothing to draw\n")
        return
    }

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    var scene = virtualShadowScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = virtualShadowCamera()

    var cascades = virtualShadowRenderer(gpu, ref scene, false)
    for 3
    {
        expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let expected = expect gpu.readTarget(target)
    Swag.require(cascades.virtualShadowStats().lights == 0, "the cascades renderer shadows through virtual shadow maps")

    var unshadowed = virtualShadowRenderer(gpu, ref scene, false)
    unshadowed.settings.shadows.enabled = false
    expect unshadowed.render(ref world, camera, target, {0, 0, 0, 1})
    let open = expect gpu.readTarget(target)

    var virtual = virtualShadowRenderer(gpu, ref scene, true)
    expect virtual.render(ref world, camera, target, {0, 0, 0, 1})
    let first = virtual.virtualShadowStats()
    Console.printf("virtual shadows: first frame % lights, % drawn, % primed, % requested\n", first.lights, first.drawn, first.primed, first.requested)
    Swag.require(first.lights == 1 and first.drawn == 0 and first.primed == 0, "the first frame draws pages before any frame marked them")
    let firstImage = expect gpu.readTarget(target)
    Swag.require(differingPixels(firstImage, expected, 2) == 0, "the first frame, without pages, differs from the cascades")

    let frames = settleVirtualShadows(ref virtual, ref world, camera, target, 8)
    let stats  = virtual.virtualShadowStats()
    Swag.require(stats.drawn == 0 and stats.requested > 0 and stats.cached == stats.requested, "a static frame draws pages again")
    Swag.require(stats.primed == 1, "the pages do not serve the frame")
    Swag.require(stats.resident >= stats.requested, "the pool holds fewer pages than the frame asked for")
    let image = expect gpu.readTarget(target)

    let shadowed = differingPixels(expected, open, 8)
    let differs  = differingPixels(image, expected, 24)
    let unlike   = differingPixels(image, open, 8)
    Console.printf("virtual shadows: settled after % frames, % pages asked for, % resident, % pixels shadowed by the cascades, % by the pages, % differ\n",
                   frames, stats.requested, stats.resident, shadowed, unlike, differs)
    Swag.require(shadowed > 200, "the cascades shadow too little of the image: the test shows nothing")
    Swag.require(cast(f32, differs) < 0.15 * shadowed, "the virtual shadow maps shadow other pixels than the cascades")
    Swag.require(cast(f32, unlike) > 0.85 * shadowed, "the virtual shadow maps shadow less than the cascades")
}

// Moving one box invalidates the pages its old and new footprints touch: the next frame draws
// only those, and the others stay cached.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or not gpu.features().sampledDepth
    {
        return
    }

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    var scene = virtualShadowScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera  = virtualShadowCamera()
    var virtual = virtualShadowRenderer(gpu, ref scene, true)
    discard settleVirtualShadows(ref virtual, ref world, camera, target, 8)
    let settled = virtual.virtualShadowStats()

    let box = world.instanceOf(2)
    world.setTransform(box, Matrix4x4.createTranslation({0.25, 0, 0}))
    expect virtual.render(ref world, camera, target, {0, 0, 0, 1})
    let moved = virtual.virtualShadowStats()
    Console.printf("virtual shadows: % pages resident, moving a box invalidated %, drew %, kept % cached\n",
                   settled.resident, moved.invalidated, moved.drawn, moved.cached)
    Swag.require(moved.invalidated > 0, "moving a box invalidates no page")
    Swag.require(moved.drawn > 0 and moved.drawn <= moved.invalidated, "the frame draws other pages than those the box invalidated")
    Swag.require(moved.cached > moved.drawn, "moving a small box redraws most of the pages")

    // The frames after it settle again: the box's new place may mark a few new pages.
    let frames = settleVirtualShadows(ref virtual, ref world, camera, target, 8)
    Swag.require(frames < 8 and virtual.virtualShadowStats().drawn == 0, "the frames after the move keep drawing pages")
}
