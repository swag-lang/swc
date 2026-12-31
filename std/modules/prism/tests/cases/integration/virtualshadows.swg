#global private

using Core, Core.Math

const VirtualSize = 128_u32

// A ground under a sun of `sunDiameter` degrees, with a tall box near the camera, a low box beside
// it and a far tower, so that their shadows fall at several distances from the camera.
func virtualShadowScene(sunDiameter: f32 = 0)->Prism.Scene
{
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    addBoxNode(ref scene, {-12, -0.2, -12}, {12, 0, 12})
    addBoxNode(ref scene, {-0.5, 0, -0.5}, {0, 1.5, 0})
    addBoxNode(ref scene, {1.5, 0, 0.5}, {2, 0.6, 1})
    addBoxNode(ref scene, {-6, 0, -7}, {-5, 4, -6})
    scene.lights.add(Prism.Light{kind: .Directional, intensity: 2, angularDiameter: Angle.fromDegrees(sunDiameter)})
    var sun = Prism.Node{light: 0, hasMatrix: true}
    sun.matrix = Matrix4x4.createLookAt({0, 0, 0}, {0.5, -1, 0.3}, {0, 1, 0}).inverted()
    scene.nodes.add(#move sun)
    scene.roots.add(cast(u32, scene.nodes.count - 1))
    return scene
}

// Returns a renderer of `scene` at `quality` with hard shadows, a single-sampled scene and linear
// output, without environment, sky or contact shadows, its directional shadows through virtual
// shadow maps with `virtual`, through cascades otherwise.
func virtualShadowRenderer(gpu: IDevice, scene: *const Prism.Scene, virtual: bool, quality: Prism.RenderQuality = .Reference)->Prism.Renderer
{
    var result = expect Prism.Renderer.create(gpu, {quality: quality})
    result.settings.samples                  = 1
    result.settings.toneMapper               = .Clamp
    result.settings.environmentIntensity     = 0
    result.settings.solarSky.enabled         = false
    result.settings.contactShadows.enabled   = false
    result.settings.shadows.enabled          = true
    result.settings.shadows.softShadows      = false
    result.settings.shadows.virtual.enabled  = virtual
    result.settings.shadows.virtual.poolSize = 2048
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

// Returns the pixels of `a` and `b` whose channels differ by more than `tolerance`, among those
// `under` leaves black: the pixels of what `a` and `b` add to an empty background.
func differingPixelsOver(a, b: Pixel.Image, tolerance: s32, under: Pixel.Image)->u32
{
    var result = 0_u32
    for y in a.height
    {
        for x in a.width
        {
            let px = cast(s32, x)
            let py = cast(s32, y)
            let u  = under.pixelColor(px, py)
            if cast(s32, u.r) + cast(s32, u.g) + cast(s32, u.b) <= 8 and differsAt(a, b, px, py, tolerance)
            {
                result += 1
            }
        }
    }

    return result
}

// Returns true if a channel of the pixel (`x`, `y`) differs between `a` and `b` by more than
// `tolerance`.
func differsAt(a, b: Pixel.Image, x, y: s32, tolerance: s32)->bool
{
    let p = a.pixelColor(x, y)
    let q = b.pixelColor(x, y)
    return Math.abs(cast(s32, p.r) - cast(s32, q.r)) > tolerance or
           Math.abs(cast(s32, p.g) - cast(s32, q.g)) > tolerance or
           Math.abs(cast(s32, p.b) - cast(s32, q.b)) > tolerance
}

// Returns the pixels `image` darkens by more than `tolerance` from `open` that `expected` leaves
// within `tolerance` of it: shadow where the reference has none, as a seam between levels or acne
// would cast.
func spuriousShadow(image, expected, open: Pixel.Image, tolerance: s32)->u32
{
    var result = 0_u32
    for y in image.height
    {
        for x in image.width
        {
            let p        = image.pixelColor(cast(s32, x), cast(s32, y))
            let e        = expected.pixelColor(cast(s32, x), cast(s32, y))
            let o        = open.pixelColor(cast(s32, x), cast(s32, y))
            let darkened = cast(s32, o.r) + cast(s32, o.g) + cast(s32, o.b) - cast(s32, p.r) - cast(s32, p.g) - cast(s32, p.b)
            let shadowed = cast(s32, o.r) + cast(s32, o.g) + cast(s32, o.b) - cast(s32, e.r) - cast(s32, e.g) - cast(s32, e.b)
            if darkened > 3 * tolerance and shadowed <= 3 * tolerance
            {
                result += 1
            }
        }
    }

    return result
}

// Renders a frame of `world` through `camera` into `target`, waits for it, and returns the
// counters of the virtual shadow maps of `renderer` for it.
func renderVirtualFrame(renderer: *Prism.Renderer, world: *Prism.RenderWorld, camera: Prism.OrbitCamera, target: TargetHandle)->Prism.VirtualShadowStats
{
    expect renderer.render(world, camera, target, {0, 0, 0, 1})
    discard expect Prism.readTarget(renderer.device, target)
    return renderer.virtualShadowStats()
}

// Renders frames of `world` through `camera` until the pages of the virtual shadow maps of
// `renderer` serve a frame that draws none and leaves none waiting, nor any page of a coarse level
// waiting for its turn, at most `limit`, and returns
// the frames it took. The pages the transparent surfaces mark come a frame late; the fog marks its
// pages before the allocation, so they come with the first frame.
func settleVirtualShadows(renderer: *Prism.Renderer, world: *Prism.RenderWorld, camera: Prism.OrbitCamera, target: TargetHandle, limit: u32)->u32
{
    for frame in limit
    {
        let stats = renderVirtualFrame(renderer, world, camera, target)
        if stats.primed != 0 and stats.drawn == 0 and stats.waiting == 0 and stats.deferred == 0
        {
            return cast(u32, frame + 1)
        }
    }

    return limit
}

// A page bucket names its compacted instances with a first instance in the indirect arguments.
// On a reduced device profile the CPU lists still feed virtual pages and camera culling stays on.
#[Swag.TestTag("integration.renderer.vulkan.indirectprofile")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features = gpu.features()
    if not features.compute or not features.indirect or not features.sampledDepth
    {
        reportSkippedCase()
        return
    }

    var scene = virtualShadowScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = virtualShadowCamera()
    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    Gpu.Diagnostics.setIndirectCount(device, false)
    defer Gpu.Diagnostics.setIndirectCount(device, features.indirectCount)
    if features.indirectFirstInstance
    {
        var capable = virtualShadowRenderer(gpu, ref scene, true)
        capable.settings.gpuCulling = true
        capable.settings.gpuOcclusion = false
        let stats = renderVirtualFrame(ref capable, ref world, camera, target)
        Swag.require(stats.drawn != 0 and capable.viewState.shadowCulling.buckets.count != 0)
    }

    Gpu.Diagnostics.setIndirectFirstInstance(device, false)
    defer Gpu.Diagnostics.setIndirectFirstInstance(device, features.indirectFirstInstance)
    var reduced = virtualShadowRenderer(gpu, ref scene, true)
    reduced.settings.gpuCulling = true
    reduced.settings.gpuOcclusion = false
    let stats = renderVirtualFrame(ref reduced, ref world, camera, target)
    Swag.require(stats.drawn != 0 and stats.casterDraws != 0)
    Swag.require(not reduced.viewState.shadowCulling.active and reduced.viewState.shadowCulling.buckets.isEmpty())
    Swag.require(livePasses(ref reduced, "instance culling") == 1)
    let fallback = expect Prism.readTarget(gpu, target)

    var reference = virtualShadowRenderer(gpu, ref scene, true)
    reference.settings.gpuCulling = true
    reference.settings.gpuOcclusion = false
    reference.settings.gpuShadowCulling = false
    discard renderVirtualFrame(ref reference, ref world, camera, target)
    let expected = expect Prism.readTarget(gpu, target)
    Swag.require(differingPixels(fallback, expected, 0) == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A page with several compatible casters preserves its coverage across indirect command splits.
#[Swag.TestTag("integration.renderer.vulkan.drawlimit")]
#test
{
    const Boxes = 8_u32
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features = gpu.features()
    if not features.compute or not features.sampledDepth or not features.indirectCount or features.maxIndirectDrawCount < Boxes
    {
        reportSkippedCase()
        return
    }

    var scene = virtualShadowScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    for index in Boxes - 1
    {
        let offset = Vector3{cast(f32, index % 4) * 0.6 - 1.8, 0, cast(f32, index / 4) * 0.8 - 1}
        discard world.add(1, Matrix4x4.createTranslation(offset))
    }

    let camera = virtualShadowCamera()
    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    let saved = Gpu.Diagnostics.limitIndirectDraws(device, 2)
    defer discard Gpu.Diagnostics.limitIndirectDraws(device, saved)
    var limited = virtualShadowRenderer(gpu, ref scene, true)
    let before = device.stats().draws
    let stats = renderVirtualFrame(ref limited, ref world, camera, target)
    let limitedDraws = device.stats().draws - before
    let limitedImage = expect Prism.readTarget(gpu, target)
    Swag.require(stats.drawn != 0 and stats.casterDraws >= Boxes)

    discard Gpu.Diagnostics.limitIndirectDraws(device, saved)
    var reference = virtualShadowRenderer(gpu, ref scene, true)
    let referenceBefore = device.stats().draws
    let referenceStats = renderVirtualFrame(ref reference, ref world, camera, target)
    let expected = expect Prism.readTarget(gpu, target)
    Swag.require(referenceStats.drawn == stats.drawn and referenceStats.casterDraws == stats.casterDraws)
    Swag.require(device.stats().draws - referenceBefore < limitedDraws)
    Swag.require(differingPixels(limitedImage, expected, 0) == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A sunlit scene shadows its ground through the pages of a virtual shadow map from its first
// frame: the GPU allocates and draws the pages the depth of the frame marks before the shading
// reads them, with no cascade, and a static frame after it draws none, every page cached, through
// no page slot. The image matches the cascades but along the shadow edges, which the finer pages
// draw sharper, and over the lit ground, whose pages at several levels shadow none of it, the
// same. The pages asked for and the pixels are those the allocator of the CPU, which drew the
// marked pages a frame later, settled on: 26 pages, 766 pixels shadowed, 76 differing from the
// cascades and 19 darkened by the pages alone.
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
    for _ in 3
    {
        expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let expected = expect Prism.readTarget(gpu, target)
    Swag.require(cascades.virtualShadowStats().lights == 0, "the cascades renderer shadows through virtual shadow maps")

    var unshadowed = virtualShadowRenderer(gpu, ref scene, false)
    unshadowed.settings.shadows.enabled = false
    expect unshadowed.render(ref world, camera, target, {0, 0, 0, 1})
    let open = expect Prism.readTarget(gpu, target)

    var virtual = virtualShadowRenderer(gpu, ref scene, true)
    virtual.settings.shadows.virtual.fullPagesPerFrame = 256
    let first        = renderVirtualFrame(ref virtual, ref world, camera, target)
    let firstImage   = expect Prism.readTarget(gpu, target)
    var cascadeViews = 0_u32
    for view in virtual.shadows.views.toSlice()[0 until virtual.shadows.viewCount] where not view.paged
    {
        cascadeViews += 1
    }

    Console.printf("virtual shadows: first frame % lights, % requested, % drawn, % waiting, % slots, % primed, % cascade views\n",
                   first.lights,
                   first.requested,
                   first.drawn,
                   first.waiting,
                   first.slots,
                   first.primed,
                   cascadeViews)
    Swag.require(first.lights == 1 and first.primed == 1 and cascadeViews == 0, "the first frame shadows through cascades")
    Swag.require(first.requested > 0 and first.drawn == first.requested and first.waiting == 0, "the first frame does not draw every page it marks")

    // Each slot draws only the casters whose boxes reach the page it received, and a slot without
    // a page draws none: the slots that draw are the pages drawn.
    Console.printf("virtual shadows: first frame % slots draw for % pages, % caster draws of % in their views, % per drawing slot\n",
                   first.drawingSlots,
                   first.drawn,
                   first.casterDraws,
                   first.viewDraws,
                   cast(f32, first.casterDraws) / Math.max(first.drawingSlots, 1))
    Swag.require(first.drawingSlots == first.drawn and first.shortSlots == 0, "a page slot without a page draws, or a page is left undrawn")
    Swag.require(first.casterDraws < first.viewDraws, "the page slots draw every caster of their views")

    let frames = settleVirtualShadows(ref virtual, ref world, camera, target, 8)
    let stats  = virtual.virtualShadowStats()
    Swag.require(frames == 1 and stats.drawn == 0 and stats.slots == 0, "a static frame after the first draws pages")
    Swag.require(stats.requested == first.requested and stats.cached == stats.requested, "a static frame does not keep every page cached")
    Swag.require(stats.primed == 1, "the pages do not serve the frame")
    Swag.require(stats.resident >= stats.requested and stats.evicted == 0, "the pool holds fewer pages than the frame asked for")
    let image = expect Prism.readTarget(gpu, target)
    Swag.require(differingPixels(firstImage, image, 2) == 0, "the first frame shadows otherwise than the frames after it")

    let shadowed = differingPixels(expected, open, 8)
    let differs  = differingPixels(image, expected, 24)
    let unlike   = differingPixels(image, open, 8)
    let spurious = spuriousShadow(image, expected, open, 8)
    Console.printf("virtual shadows: settled after % frames, % pages asked for, % resident, % pixels shadowed by the cascades, % by the pages, % differ, % shadowed only by the pages\n",
                   frames,
                   stats.requested,
                   stats.resident,
                   shadowed,
                   unlike,
                   differs,
                   spurious)
    Swag.require(shadowed > 200, "the cascades shadow too little of the image: the test shows nothing")
    Swag.require(cast(f32, differs) < 0.15 * shadowed, "the virtual shadow maps shadow other pixels than the cascades")
    Swag.require(cast(f32, unlike) > 0.85 * shadowed, "the virtual shadow maps shadow less than the cascades")

    // The lit ground spans several levels: a seam between them or acne would darken it.
    Swag.require(cast(f32, spurious) < 0.05 * shadowed, "the virtual shadow maps darken lit ground: a seam between levels or acne")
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
        reportSkippedCase()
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
    let moved = renderVirtualFrame(ref virtual, ref world, camera, target)
    Console.printf("virtual shadows: % pages resident, moving a box invalidated %, drew %, kept % cached\n",
                   settled.resident,
                   moved.invalidated,
                   moved.drawn,
                   moved.cached)
    Swag.require(moved.invalidated > 0, "moving a box invalidates no page")
    Swag.require(moved.drawn > 0 and moved.drawn <= moved.invalidated, "the frame draws other pages than those the box invalidated")
    Swag.require(moved.redrawn > 0 and moved.redrawn <= moved.drawn, "the frame did not count its refreshed shadow pages")
    Swag.require(moved.cached > moved.drawn, "moving a small box redraws most of the pages")
    Swag.require(moved.slots < settled.requested, "moving a small box records a page slot for most of the pages")

    // The frames after it settle again: the box's new place may mark a few new pages.
    let frames = settleVirtualShadows(ref virtual, ref world, camera, target, 8)
    Swag.require(frames < 8 and virtual.virtualShadowStats().drawn == 0, "the frames after the move keep drawing pages")
}

// Places the low box of [[virtualShadowScene]], stretched into a long bar, turned about the
// vertical at step `step`, as a swinging string of lights turns.
func swungBar(step: u32)->Matrix4x4
{
    let center   = Vector3{1.75, 0.3, 0.75}
    let rotation = Matrix4x4.createTRS({}, Quaternion.fromAxisAngle({0, 1, 0}, 0.4 + 0.3 * cast(f32, step)), {1, 1, 1})
    let toCenter = Matrix4x4.createTranslation({-center.x, -center.y, -center.z})
    let stretch  = toCenter.multiplied(Matrix4x4.createScale({8, 1, 0.4}))
    return stretch.multiplied(rotation).multiplied(Matrix4x4.createTranslation({center.x - 2, center.y, center.z - 1}))
}

// A long bar that keeps swinging draws alone over the static depths of its pages: past its first
// move, which redraws its pages whole, each move takes moving slots, which start from the depths
// of the still casters the static pool kept, and only the pages along the bar, not those of its
// world box. The settled image is the one a fresh renderer draws of the bar at its last place.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    var scene  = virtualShadowScene()
    let camera = virtualShadowCamera()

    var world: Prism.RenderWorld
    world.extract(ref scene)
    var virtual = virtualShadowRenderer(gpu, ref scene, true)
    discard settleVirtualShadows(ref virtual, ref world, camera, target, 8)

    let box         = world.instanceOf(2)
    var movingSlots = 0_u32
    for step in 4
    {
        world.setTransform(box, swungBar(cast(u32, step)))
        let moved = renderVirtualFrame(ref virtual, ref world, camera, target)
        Swag.require(moved.movingInstances == 1, "the moved box is not the one moving instance")
        if step > 0
        {
            movingSlots += moved.movingSlots
        }
    }

    Console.printf("virtual shadows: a bar swung 4 times took % moving slots after its first move\n", movingSlots)
    Swag.require(movingSlots > 0, "a bar that keeps moving redraws its pages whole")
    discard settleVirtualShadows(ref virtual, ref world, camera, target, 12)
    Swag.require(virtual.virtualShadowStats().deferred == 0, "the coarse levels keep their moving casters waiting")
    let image = expect Prism.readTarget(gpu, target)

    var fresh: Prism.RenderWorld
    fresh.extract(ref scene)
    fresh.setTransform(fresh.instanceOf(2), swungBar(3))
    var reference = virtualShadowRenderer(gpu, ref scene, true)
    discard settleVirtualShadows(ref reference, ref fresh, camera, target, 8)
    let expected = expect Prism.readTarget(gpu, target)
    let differs  = differingPixels(image, expected, 2)
    Console.printf("virtual shadows: the swung bar differs from a fresh render by % pixels\n", differs)
    Swag.require(differs == 0, "the pages of a moving bar shadow otherwise than a fresh render of its place")
}

// Moving casters of one mesh draw into each page slot as one indirect draw of several records when
// the device takes them, with the shadows of one draw per caster.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Boxes = 8_u32
    const Steps = 5_u32

    // Moves the boxes for a few frames, and returns the last image, and the draws and the moving page
    // slots those frames took. The coarse levels take their moving slots in their turn alone.
    func moveBoxes(merges: bool)->struct {image: Pixel.Image, draws: u64, slots: u32, merges: bool}
    {
        let device = openTestDevice()
        defer closeTestDevice(device)
        let gpu: IDevice = device
        Gpu.Diagnostics.setIndirectCount(device, device.features().indirectCount and merges)
        let features = gpu.features()
        if not features.compute or not features.sampledDepth
        {
            var none: #returntype
            return none
        }

        let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
        defer gpu.destroyTarget(target)
        var scene = virtualShadowScene()
        for index in 1 until Boxes
        {
            scene.nodes.add(Prism.Node{mesh: 1, translation: {cast(f32, index % 4) - 1.5, 0, cast(f32, index / 4) * 1.5 - 1}})
            scene.roots.add(cast(u32, scene.nodes.count - 1))
        }

        var world: Prism.RenderWorld
        world.extract(ref scene)
        let camera  = virtualShadowCamera()
        var virtual = virtualShadowRenderer(gpu, ref scene, true)
        discard settleVirtualShadows(ref virtual, ref world, camera, target, 8)

        var before: u64
        var slots:  u32
        for step in Steps
        {
            for index in Boxes
            {
                let node  = index ? cast(u32, scene.nodes.count) - index : 1
                let place = scene.nodes[node].translation + Vector3{0.1 * cast(f32, step + 1), 0, 0.03 * cast(f32, step * index)}
                world.setTransform(world.instanceOf(node), Matrix4x4.createTranslation(place))
            }

            // The first move redraws the pages whole.
            if step == 1
            {
                before = device.stats().draws
            }

            let moved = renderVirtualFrame(ref virtual, ref world, camera, target)
            Swag.require(moved.movingInstances == Boxes)
            if step > 0
            {
                slots += moved.movingSlots
            }
        }

        Swag.require(device.stats().validationMessages == 0)
        return {expect Prism.readTarget(gpu, target), device.stats().draws - before, slots, features.indirectCount}
    }

    let merged = moveBoxes(true)
    if not merged.merges
    {
        return
    }

    let single = moveBoxes(false)
    Swag.require(merged.slots > 0 and merged.slots == single.slots, "both ways do not take the same moving slots")
    Console.printf("virtual shadows: % moving boxes took % draws merged, % one by one\n", Boxes, merged.draws, single.draws)
    Swag.require(not single.merges and merged.draws < single.draws, "the moving casters of one mesh do not merge")
    Swag.require(differingPixels(merged.image, single.image, 0) == 0, "the merged moving casters shadow otherwise than single ones")
}

// A pool too small for the pages a frame asks for keeps those it holds: each frame asks for every
// page it holds again, so no page it samples loses its room. The pages left without room wait,
// the frame shadowed by the coarser levels, which hold theirs first, and a static frame draws
// none.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    var scene = virtualShadowScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera  = virtualShadowCamera()
    var virtual = virtualShadowRenderer(gpu, ref scene, true)
    virtual.settings.shadows.virtual.poolSize = 512
    let first = renderVirtualFrame(ref virtual, ref world, camera, target)
    Console.printf("virtual shadows: a pool of % pages, the first frame asks for %, draws %, leaves % waiting\n",
                   first.poolPages,
                   first.requested,
                   first.drawn,
                   first.waiting)
    Swag.require(first.poolPages == 16 and first.requested > first.poolPages, "the frame fits the small pool: the test shows nothing")
    Swag.require(first.drawn == first.poolPages and
                 first.resident == first.poolPages and
                 first.waiting == first.requested - first.drawn,
                 "the first frame does not fill the pool")

    for _ in 3
    {
        let stats = renderVirtualFrame(ref virtual, ref world, camera, target)
        Swag.require(stats.evicted == 0 and stats.drawn == 0, "a full pool evicts a page the frame asks for")
        Swag.require(stats.cached == stats.poolPages and stats.resident == stats.poolPages, "a full pool loses a page the frame samples")
        Swag.require(stats.waiting == first.waiting, "the pages without room change while nothing moves")
    }
}

// At High quality, which draws the opaque surfaces through the visibility buffer and culls on the
// GPU, the pages alone shadow the frame through the visibility resolve once settled: without fog
// or transparent surfaces no cascade is drawn, and the image matches the cascades of the same
// quality.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    var scene = virtualShadowScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = virtualShadowCamera()

    var cascades = virtualShadowRenderer(gpu, ref scene, false, .High)
    cascades.settings.volumetricFog.enabled = false
    for _ in 3
    {
        expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let expected = expect Prism.readTarget(gpu, target)
    cascades.settings.shadows.enabled = false
    expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    let open = expect Prism.readTarget(gpu, target)

    var virtual = virtualShadowRenderer(gpu, ref scene, true, .High)
    virtual.settings.volumetricFog.enabled = false

    // The slots cull the instances and cluster draws the GPU culled for their views.
    let first = renderVirtualFrame(ref virtual, ref world, camera, target)
    Console.printf("virtual shadows: at High quality, the first frame % slots draw for % pages, % caster draws of % in their views\n",
                   first.drawingSlots,
                   first.drawn,
                   first.casterDraws,
                   first.viewDraws)
    Swag.require(first.drawingSlots == first.drawn and first.shortSlots == 0, "a page slot without a page draws at High quality")
    Swag.require(first.casterDraws < first.viewDraws, "the page slots draw every caster of their views at High quality")
    let frames = 1 + settleVirtualShadows(ref virtual, ref world, camera, target, 7)

    // The temporal resolve of High quality converges over as many frames as the cascades took.
    var stats = virtual.virtualShadowStats()
    for _ in frames until 3
    {
        stats = renderVirtualFrame(ref virtual, ref world, camera, target)
        Swag.require(stats.drawn == 0, "a static frame at High quality draws pages")
    }

    let image        = expect Prism.readTarget(gpu, target)
    let differs      = differingPixels(image, expected, 24)
    var cascadeViews = 0_u32
    for view in virtual.shadows.views.toSlice()[0 until virtual.shadows.viewCount] where not view.paged
    {
        cascadeViews += 1
    }

    let shadowed = differingPixels(expected, open, 8)
    let unlike   = differingPixels(image, open, 8)
    let spurious = spuriousShadow(image, expected, open, 8)
    Console.printf("virtual shadows: high quality settled after % frames, % pages, % cascade views, % pixels shadowed by the cascades, % by the pages, % differ, % shadowed only by the pages\n",
                   frames,
                   stats.requested,
                   cascadeViews,
                   shadowed,
                   unlike,
                   differs,
                   spurious)
    Swag.require(frames < 8 and stats.primed == 1 and stats.drawn == 0 and stats.cached == stats.requested, "the pages do not settle at High quality")
    Swag.require(cascadeViews == 0, "a settled frame without fog or transparent surfaces draws cascades")

    // The filtered edge of a finer page is narrower than that of a cascade: fewer pixels darken
    // past the threshold along the edges, none differs much.
    Swag.require(shadowed > 200 and cast(f32, unlike) > 0.8 * shadowed, "the virtual shadow maps shadow less than the cascades at High quality")
    Swag.require(cast(f32, differs) < 0.15 * shadowed, "the virtual shadow maps shadow other pixels than the cascades at High quality")
    Swag.require(cast(f32, spurious) < 0.05 * shadowed, "the virtual shadow maps darken lit ground at High quality: a seam between levels or acne")
}

// Returns the shadow views of the last frame of `renderer` that are not pages of a virtual shadow
// map: its cascades and the views of its local lights.
func cascadeViewsOf(renderer: *const Prism.Renderer)->u32
{
    var result = 0_u32
    for view in renderer.shadows.views.toSlice()[0 until renderer.shadows.viewCount] where not view.paged
    {
        result += 1
    }

    return result
}

// Returns the pixels of `image` whose red exceeds both green and blue by more than `margin`.
func reddish(image: Pixel.Image, margin: s32)->u32
{
    var result = 0_u32
    for y in image.height
    {
        for x in image.width
        {
            let p = image.pixelColor(cast(s32, x), cast(s32, y))
            if cast(s32, p.r) - cast(s32, p.g) > margin and cast(s32, p.r) - cast(s32, p.b) > margin
            {
                result += 1
            }
        }
    }

    return result
}

// A slab that lets half the red light through and blocks the rest casts a red shadow on the
// ground: the pages draw it into the filter pool, and the settled frame, which draws no cascade,
// tints the same ground red as the cascades and their filter maps do.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    var scene = virtualShadowScene()
    scene.materials.add(Prism.Material{metallic: 0, diffuseTransmission: {factor: 0.5, color: {1, 0, 0}}})
    addBoxNode(ref scene, {0.4, 1.2, 0.4}, {1.6, 1.22, 1.6})
    scene.meshes[scene.meshes.count - 1].primitives[0].material = cast(u32, scene.materials.count - 1)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = virtualShadowCamera()

    var cascades = virtualShadowRenderer(gpu, ref scene, false, .High)
    cascades.settings.volumetricFog.enabled = false
    for _ in 3
    {
        expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let expected = expect Prism.readTarget(gpu, target)
    cascades.settings.shadows.enabled = false
    expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    let open = expect Prism.readTarget(gpu, target)

    var virtual = virtualShadowRenderer(gpu, ref scene, true, .High)
    virtual.settings.volumetricFog.enabled = false
    let frames = settleVirtualShadows(ref virtual, ref world, camera, target, 12)

    // The temporal resolve of High quality converges over as many frames as the cascades took.
    var stats = virtual.virtualShadowStats()
    for _ in frames until 3
    {
        stats = renderVirtualFrame(ref virtual, ref world, camera, target)
    }

    let image = expect Prism.readTarget(gpu, target)

    let shadowed = differingPixels(expected, open, 8)
    let tinted   = reddish(expected, 16)
    let paged    = reddish(image, 16)
    let differs  = differingPixels(image, expected, 24)
    Console.printf("virtual shadows: tinted slab settled after % frames, % pages, % cascade views, % pixels shadowed by the cascades, % tinted by them, % by the pages, % differ\n",
                   frames,
                   stats.requested,
                   cascadeViewsOf(ref virtual),
                   shadowed,
                   tinted,
                   paged,
                   differs)
    Swag.require(frames < 12 and stats.primed == 1 and stats.drawn == 0, "the pages of a scene with a light-filtering caster do not settle")
    Swag.require(virtual.shadows.virtual.filterPool.isValid(), "a scene with a light-filtering caster has no filter pool")
    Swag.require(cascadeViewsOf(ref virtual) == 0, "a settled frame with a light-filtering caster draws cascades")
    Swag.require(tinted > 100, "the cascades tint too little of the ground red: the test shows nothing")
    Swag.require(Math.abs(cast(f32, paged) - cast(f32, tinted)) < 0.2 * tinted, "the pages tint other ground than the cascades")
    Swag.require(cast(f32, differs) < 0.15 * shadowed, "the pages of a light-filtering caster shadow other pixels than the cascades")
}

// Returns a renderer of `scene` at High quality, its directional shadows through virtual shadow
// maps with `virtual`, through cascades otherwise, in a uniform medium of the volumetric fog that
// keeps no history, so that one frame shows the light its cells scatter.
func foggyShadowRenderer(gpu: IDevice, scene: *const Prism.Scene, virtual: bool)->Prism.Renderer
{
    var result = virtualShadowRenderer(gpu, scene, virtual, .High)
    with ref result.settings.volumetricFog
    {
        .enabled       = true
        .density       = 0.12
        .heightFalloff = 0
        .noiseStrength = 0
        .ambient       = 0
        .anisotropy    = 0.5
        .maxDistance   = 16
        .temporalBlend = 1
    }

    return result
}

// The volumetric fog reads and marks the pages: it marks the cells it lights before the GPU
// allocates the pages, so the first frame draws every page the fog asks for and the second draws
// none, with no cascade, and the light the fog scatters, shadowed by the boxes, matches the fog of
// the cascades.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or
       not gpu.features().sampledDepth or
       not gpu.features().volumeTextures
    {
        return
    }

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    var scene = virtualShadowScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = virtualShadowCamera()

    var cascades = foggyShadowRenderer(gpu, ref scene, false)
    for _ in 3
    {
        expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let expected = expect Prism.readTarget(gpu, target)
    cascades.settings.volumetricFog.enabled = false
    expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    let clear = expect Prism.readTarget(gpu, target)

    var virtual = foggyShadowRenderer(gpu, ref scene, true)
    virtual.settings.shadows.virtual.fullPagesPerFrame = 256
    let first  = renderVirtualFrame(ref virtual, ref world, camera, target)
    let frames = 1 + settleVirtualShadows(ref virtual, ref world, camera, target, 11)
    let stats  = virtual.virtualShadowStats()
    let image  = expect Prism.readTarget(gpu, target)
    let views  = cascadeViewsOf(ref virtual)

    // Without its shadows, the fog scatters the sun in front of the shadowed ground as well.
    virtual.settings.shadows.enabled = false
    expect virtual.render(ref world, camera, target, {0, 0, 0, 1})
    let unshadowed = expect Prism.readTarget(gpu, target)

    let fogged  = differingPixels(expected, clear, 8)
    let shafts  = differingPixels(image, unshadowed, 8)
    let differs = differingPixels(image, expected, 16)
    Console.printf("virtual shadows: fog drew % of its % pages on the first frame through % slots, % waiting\n", first.drawn, first.requested, first.slots, first.waiting)
    Console.printf("virtual shadows: fog settled after % frames, % pages, % cascade views, % pixels fogged, % shadowed, % differ from the fog of the cascades, by % at most\n",
                   frames,
                   stats.requested,
                   views,
                   fogged,
                   shafts,
                   differs,
                   largestDifference(image, expected))
    Swag.require(first.waiting == 0 and first.drawn == first.requested, "the fog asks for pages after the first frame")
    Swag.require(frames == 2 and stats.requested == first.requested, "the fog asks for pages the frame before did not draw")
    Swag.require(stats.primed == 1 and stats.drawn == 0, "the pages of a foggy frame do not settle")
    Swag.require(views == 0, "a settled foggy frame draws a cascade for the fog")
    Swag.require(fogged > 0.5 * VirtualSize * VirtualSize, "the fog shows too little: the test shows nothing")
    Swag.require(shafts > 200, "the fog and the ground lit through the pages are not shadowed")
    Swag.require(cast(f32, differs) < 0.1 * shafts, "the fog lit through the pages differs from the fog of the cascades")
}

// A blended slab over the boxes, with no ground under it, takes their shadows through the pages:
// its fragments mark the pages they read where fragment shaders write, more than the boxes alone
// ask for, the settled frame draws no cascade, and the slab is shadowed where the cascades shadow
// it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or
       not gpu.features().sampledDepth or
       not gpu.features().fragmentStores
    {
        return
    }

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    let camera = virtualShadowCamera()
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    addBoxNode(ref scene, {-0.5, 0, -0.5}, {0, 1.5, 0})
    addBoxNode(ref scene, {-1.2, 0, 0.6}, {-0.8, 3, 1})
    scene.lights.add(Prism.Light{kind: .Directional, intensity: 2})
    var sun = Prism.Node{light: 0, hasMatrix: true}
    sun.matrix = Matrix4x4.createLookAt({0, 0, 0}, {0.5, -1, 0.3}, {0, 1, 0}).inverted()
    scene.nodes.add(#move sun)
    scene.roots.add(cast(u32, scene.nodes.count - 1))

    var boxesWorld: Prism.RenderWorld
    boxesWorld.extract(ref scene)
    var alone = virtualShadowRenderer(gpu, ref scene, true, .High)
    alone.settings.volumetricFog.enabled = false
    discard settleVirtualShadows(ref alone, ref boxesWorld, camera, target, 12)
    let boxPages = alone.virtualShadowStats().requested
    alone.settings.shadows.enabled = false
    expect alone.render(ref boxesWorld, camera, target, {0, 0, 0, 1})
    let bare = expect Prism.readTarget(gpu, target)

    scene.materials.add(Prism.Material{baseColor: {0.6, 0.8, 1, 0.7}, metallic: 0, roughness: 1, alphaMode: .Blend})
    addBoxNode(ref scene, {-3, 0.8, -2.5}, {4, 0.82, 3})
    scene.meshes[scene.meshes.count - 1].primitives[0].material = cast(u32, scene.materials.count - 1)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var virtual = virtualShadowRenderer(gpu, ref scene, true, .High)
    virtual.settings.volumetricFog.enabled = false
    let frames = settleVirtualShadows(ref virtual, ref world, camera, target, 12)
    let stats  = virtual.virtualShadowStats()
    let image  = expect Prism.readTarget(gpu, target)
    let views  = cascadeViewsOf(ref virtual)

    // The blended slab changes from one frame to the next: every image is the same frame.
    var cascades = virtualShadowRenderer(gpu, ref scene, false, .High)
    cascades.settings.volumetricFog.enabled = false
    for _ in frames
    {
        expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let expected   = expect Prism.readTarget(gpu, target)
    var unshadowed = virtualShadowRenderer(gpu, ref scene, false, .High)
    unshadowed.settings.volumetricFog.enabled = false
    unshadowed.settings.shadows.enabled       = false
    for _ in frames
    {
        expect unshadowed.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let open = expect Prism.readTarget(gpu, target)

    // Only the pixels of the slab over the empty background count: the other tests compare the
    // shadows the boxes take.
    let shadowed = differingPixelsOver(expected, open, 8, bare)
    let unlike   = differingPixelsOver(image, open, 8, bare)
    let differs  = differingPixelsOver(image, expected, 24, bare)
    Console.printf("virtual shadows: blended slab settled after % frames, % pages, % without the slab, % cascade views, % pixels shadowed by the cascades, % by the pages, % differ\n",
                   frames,
                   stats.requested,
                   boxPages,
                   views,
                   shadowed,
                   unlike,
                   differs)
    Swag.require(frames < 12 and stats.primed == 1 and stats.drawn == 0, "the pages of a frame with a blended slab do not settle")
    Swag.require(stats.requested > boxPages, "the blended slab marks no page of its own")
    Swag.require(views == 0, "a settled frame with a blended slab draws cascades")
    Swag.require(shadowed > 100 and cast(f32, unlike) > 0.8 * shadowed, "the blended slab takes less shadow through the pages than through the cascades")
    Swag.require(cast(f32, differs) < 0.15 * shadowed, "the blended slab is shadowed elsewhere through the pages than through the cascades")
}

// Returns the image of `scene` through `camera` once the pages of the virtual shadow maps of a
// renderer settled, its level bias `bias` and the share of a level it blends with the next one
// `blend`.
func settledVirtualImage(gpu: IDevice, scene: *const Prism.Scene, world: *Prism.RenderWorld, camera: Prism.OrbitCamera, target: TargetHandle, bias, blend: f32)->Pixel.Image
{
    var renderer = virtualShadowRenderer(gpu, scene, true)
    renderer.settings.shadows.virtual.levelBias = bias
    renderer.shadows.virtual.levelBlend         = blend
    let frames = settleVirtualShadows(ref renderer, world, camera, target, 8)
    Swag.require(frames < 8, "the pages do not settle")
    return expect Prism.readTarget(gpu, target)
}

// Returns the largest difference of a channel between `a` and `b`.
func largestDifference(a, b: Pixel.Image)->s32
{
    var result = 0
    for y in a.height
    {
        for x in a.width
        {
            let p = a.pixelColor(cast(s32, x), cast(s32, y))
            let q = b.pixelColor(cast(s32, x), cast(s32, y))
            result = Math.max(result, Math.abs(cast(s32, p.r) - cast(s32, q.r)))
            result = Math.max(result, Math.abs(cast(s32, p.g) - cast(s32, q.g)))
            result = Math.max(result, Math.abs(cast(s32, p.b) - cast(s32, q.b)))
        }
    }

    return result
}

// The end of each level blends with the next one, so that the pixels where the footprint reaches
// the next level show no seam: a small change of the level bias, which moves where the pixels
// change levels, changes the blended image a little, and the image that changes levels at once
// by the whole difference between two levels.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    var scene = virtualShadowScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = virtualShadowCamera()

    let blend   = Prism.VirtualShadowMaps.LevelBlend
    let blended = settledVirtualImage(gpu, ref scene, ref world, camera, target, 0, blend)
    let moved   = settledVirtualImage(gpu, ref scene, ref world, camera, target, 0.1, blend)
    let abrupt  = settledVirtualImage(gpu, ref scene, ref world, camera, target, 0, 0)
    let jumped  = settledVirtualImage(gpu, ref scene, ref world, camera, target, 0.1, 0)
    let smooth  = largestDifference(blended, moved)
    let seam    = largestDifference(abrupt, jumped)
    let changed = differingPixels(blended, moved, 8)
    let jumps   = differingPixels(abrupt, jumped, 8)
    Console.printf("virtual shadows: moving the levels changes % pixels by % at most when blended, % pixels by % at most when not\n",
                   changed,
                   smooth,
                   jumps,
                   seam)
    Swag.require(seam > 32 and jumps > 20, "changing levels at once shows no seam: the test shows nothing")
    Swag.require(smooth <= 16 and changed * 10 < jumps, "the blended levels show a seam where the pixels change levels")
}

// A sun of a large disk casts penumbrae wider than the border of a page: they are filtered from
// coarser levels and match the soft shadow of the cascades.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    var scene = virtualShadowScene(24)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = virtualShadowCamera()

    var cascades = virtualShadowRenderer(gpu, ref scene, false)
    cascades.settings.shadows.softShadows = true
    for _ in 3
    {
        expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let expected = expect Prism.readTarget(gpu, target)
    cascades.settings.shadows.softShadows = false
    expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    let hard = expect Prism.readTarget(gpu, target)
    cascades.settings.shadows.enabled = false
    expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    let open = expect Prism.readTarget(gpu, target)

    var virtual = virtualShadowRenderer(gpu, ref scene, true)
    virtual.settings.shadows.softShadows = true
    let frames = settleVirtualShadows(ref virtual, ref world, camera, target, 8)
    let image  = expect Prism.readTarget(gpu, target)
    var narrow = virtualShadowRenderer(gpu, ref scene, true)
    narrow.settings.shadows.softShadows = true
    narrow.settings.shadows.maxPenumbra = Prism.VirtualShadowMaps.SoftTexels
    discard settleVirtualShadows(ref narrow, ref world, camera, target, 8)
    let capped = expect Prism.readTarget(gpu, target)

    let shadowed = differingPixels(expected, open, 8)
    let softened = differingPixels(expected, hard, 8)
    let paged    = differingPixels(image, hard, 8)
    let held     = differingPixels(capped, hard, 8)
    let differs  = differingPixels(image, expected, 24)
    let unlike   = differingPixels(capped, expected, 24)
    Console.printf("virtual shadows: wide penumbrae settled after % frames, % pixels shadowed, % softened by the cascades, % by the pages, % by pages within the border; % differ from the cascades, % within the border\n",
                   frames,
                   shadowed,
                   softened,
                   paged,
                   held,
                   differs,
                   unlike)
    Swag.require(frames < 8 and shadowed > 200, "the soft shadows show nothing")
    Swag.require(cast(f32, held) < 0.85 * softened, "the penumbrae fit the border of a page: the test shows nothing")
    Swag.require(Math.abs(cast(f32, paged) - cast(f32, softened)) < 0.15 * softened, "the pages soften other pixels than the cascades")
    Swag.require(cast(f32, differs) < 0.1 * shadowed and differs < unlike, "the wide penumbrae of the pages differ from those of the cascades")
}

// A multisampled scene marks the pages of the surface of each sample: its pages settle and
// shadow it as its cascades do.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()
    if not features.compute or not features.sampledDepth or (features.sampledDepthSamples & 4) == 0
    {
        Console.printf("virtual shadows: no sampled multisampled depth, nothing to draw\n")
        return
    }

    let target = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer gpu.destroyTarget(target)
    var scene = virtualShadowScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = virtualShadowCamera()

    var cascades = virtualShadowRenderer(gpu, ref scene, false)
    cascades.settings.samples = 4
    for _ in 3
    {
        expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let expected = expect Prism.readTarget(gpu, target)
    cascades.settings.shadows.enabled = false
    expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    let open = expect Prism.readTarget(gpu, target)

    var virtual = virtualShadowRenderer(gpu, ref scene, true)
    virtual.settings.samples = 4
    let frames   = settleVirtualShadows(ref virtual, ref world, camera, target, 8)
    let stats    = virtual.virtualShadowStats()
    let image    = expect Prism.readTarget(gpu, target)
    let shadowed = differingPixels(expected, open, 8)
    let unlike   = differingPixels(image, open, 8)
    let differs  = differingPixels(image, expected, 24)
    Console.printf("virtual shadows: 4 samples settled after % frames, % pages, % pixels shadowed by the cascades, % by the pages, % differ\n",
                   frames,
                   stats.requested,
                   shadowed,
                   unlike,
                   differs)
    Swag.require(frames < 8 and stats.primed == 1 and stats.drawn == 0 and stats.cached == stats.requested, "the pages of a multisampled scene do not settle")
    Swag.require(shadowed > 200 and cast(f32, unlike) > 0.85 * shadowed, "the pages shadow less of a multisampled scene than the cascades")
    Swag.require(cast(f32, differs) < 0.15 * shadowed, "the pages shadow other pixels of a multisampled scene than the cascades")
}

// Each view of a renderer has virtual shadow maps of its own: two views drawn in the same frames
// each mark and settle on pages that serve them with no page drawn again, and shadow their images
// as a renderer of their camera alone does.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    let first  = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    let second = expect gpu.createTarget({width: VirtualSize, height: VirtualSize})
    defer
    {
        gpu.destroyTarget(second)
        gpu.destroyTarget(first)
    }

    var scene = virtualShadowScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let near = virtualShadowCamera()
    var far  = virtualShadowCamera()
    far.orbit(Angle.fromDegrees(-70), Angle.fromDegrees(0))
    far.distance = 9

    // The image of each camera through the pages of a renderer of its own.
    var alone = virtualShadowRenderer(gpu, ref scene, true)
    discard settleVirtualShadows(ref alone, ref world, near, first, 8)
    let nearExpected = expect Prism.readTarget(gpu, first)
    var other        = virtualShadowRenderer(gpu, ref scene, true)
    discard settleVirtualShadows(ref other, ref world, far, first, 8)
    let farExpected = expect Prism.readTarget(gpu, first)

    var renderer = virtualShadowRenderer(gpu, ref scene, true)
    let views: [2] Prism.RenderView = [
        {view: renderer.createView(), camera: near, target: first,  settings: renderer.settings, background: {0, 0, 0, 1}},
        {view: renderer.createView(), camera: far,  target: second, settings: renderer.settings, background: {0, 0, 0, 1}}]
    var nearStats, farStats: Prism.VirtualShadowStats
    var frames = 0_u32
    for _ in 12
    {
        expect renderer.renderViews(ref world, views)
        discard expect Prism.readTarget(gpu, first)
        discard expect Prism.readTarget(gpu, second)
        frames += 1
        let nearMaps = ref renderer.stateOf(views[0].view)!.shadows.virtual
        let farMaps  = ref renderer.stateOf(views[1].view)!.shadows.virtual
        nearMaps.poll(gpu)
        farMaps.poll(gpu)
        nearStats = nearMaps.stats
        farStats  = farMaps.stats
        if nearStats.primed != 0 and
           nearStats.drawn == 0 and
           farStats.primed != 0 and
           farStats.drawn == 0
        {
            break
        }
    }

    let nearImage   = expect Prism.readTarget(gpu, first)
    let farImage    = expect Prism.readTarget(gpu, second)
    let nearDiffers = differingPixels(nearImage, nearExpected, 24)
    let farDiffers  = differingPixels(farImage, farExpected, 24)
    Console.printf("virtual shadows: two views settled after % frames, % and % pages asked for, % and % pixels differ from their own renderers\n",
                   frames,
                   nearStats.requested,
                   farStats.requested,
                   nearDiffers,
                   farDiffers)
    Swag.require(frames < 12 and nearStats.primed == 1 and farStats.primed == 1, "the pages of two views do not settle")
    Swag.require(nearStats.cached == nearStats.requested and
                 farStats.cached == farStats.requested and
                 nearStats.requested != farStats.requested,
                 "the views do not mark the pages they sample")
    Swag.require(nearDiffers < 20 and farDiffers < 20, "a view shadows its image otherwise than a renderer of its own camera")
}

// Returns a renderer of the uploaded `scene` that streams its meshes from the packs it cooks into
// `directory` and cuts their clusters on the CPU, with hard shadows through virtual shadow maps
// when `virtual` is set, through cascades otherwise, without the environment's light, the sky or
// contact shadows, with a linear output.
func streamedShadowRenderer(gpu: IDevice, scene: *const Prism.Scene, directory: string, virtual: bool)->Prism.Renderer
{
    var result = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    result.settings.samples                  = 1
    result.settings.toneMapper               = .Clamp
    result.settings.solarSky.enabled         = false
    result.settings.environmentIntensity     = 0
    result.settings.contactShadows.enabled   = false
    result.settings.gpuCulling               = false
    result.settings.shadows.enabled          = true
    result.settings.shadows.softShadows      = false
    result.settings.shadows.virtual.enabled  = virtual
    result.settings.shadows.virtual.poolSize = 2048
    expect result.upload(scene)
    result.setMeshLevelError(1)
    result.setMeshShadowLevelError(1)
    result.setMeshLevelFade(0)
    return result
}

// Draws frames of `world` until the clusters of `renderer` stop streaming and its virtual shadow
// maps, if any, settle, and returns the frames it took and the pages the streamed clusters
// invalidated along the way.
func settleStreamedShadows(renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: TargetHandle)->struct {frames: u32, invalidated: u32}
{
    var result: #returntype
    var quiet  = 0_u32
    var loaded = Swag.U32.Max
    let draw   = func|renderer, world, camera = ref camera, target, result = ref result, ref quiet, ref loaded|()->bool
    {
        expect renderer.render(world, deref camera, target, {0, 0, 0, 1})
        discard expect Prism.readTarget(renderer.device, target)
        result.frames      += 1
        result.invalidated += renderer.virtualShadowStats().invalidated
        let streaming = renderer.meshStreamingStats()
        let idle      = renderer.isStreamingSettled() and
                        streaming.pendingRegions == 0 and
                        streaming.loadedRegions == loaded
        loaded = streaming.loadedRegions
        quiet  = idle ? quiet + 1 : 0
        let pages = renderer.virtualShadowStats()
        return quiet >= 3 and
               streaming.drawnRegions > 0 and
               (pages.lights == 0 or (pages.primed != 0 and pages.drawn == 0))
    }

    Threading.waitUntil("the streamed clusters and their shadow pages settle", draw)
    return result
}

// A rippled ground of streamed clusters shadows its waves on itself through the pages. While its
// clusters stream in, those that come invalidate the pages under them, though no instance moves;
// once settled, a static frame draws no page and the image matches the cascades. Each page casts
// the cut of the clusters within its texels: drawn again, the pages of a finer level draw finer
// clusters than those of a coarser one, and no cluster coarser than a texel of its page.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.25)
    let scene = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: Prism.RenderWorld
    world.extract(ref scene)
    discard world.addLight({kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({0, 0, 0}, {1, -0.5, 0.3}, {0, 1, 0}).inverted())
    var camera: Prism.OrbitCamera
    camera.distance    = 1.5
    camera.sceneRadius = 2
    camera.orbit(Angle.fromDegrees(20), Angle.fromDegrees(60))

    var cascades = streamedShadowRenderer(gpu, ref scene, directory.toString(), false)
    discard settleStreamedShadows(ref cascades, ref world, camera, target)
    let expected = expect Prism.readTarget(gpu, target)
    cascades.settings.shadows.enabled = false
    expect cascades.render(ref world, camera, target, {0, 0, 0, 1})
    let open = expect Prism.readTarget(gpu, target)

    var virtual = streamedShadowRenderer(gpu, ref scene, directory.toString(), true)
    virtual.setMeshUploadBudget(32 * 1024)
    let settled  = settleStreamedShadows(ref virtual, ref world, camera, target)
    let stats    = virtual.virtualShadowStats()
    let image    = expect Prism.readTarget(gpu, target)
    let streamed = virtual.meshStreamingStats()
    Swag.require(streamed.drawnRegions > 0, "the renderer draws no cluster: the test shows nothing")
    Swag.require(stats.primed == 1 and
                 stats.drawn == 0 and
                 stats.cached == stats.requested,
                 "the pages of the streamed scene do not settle")
    Swag.require(settled.invalidated > 0, "the clusters that came invalidate no page")

    // The page slots drawn again draw the clusters of the cut of their level, from the finest
    // level to the coarsest. The lists are those the passes recorded, held by the frame's slot.
    virtual.shadows.virtual.invalidateDrawn()
    expect virtual.render(ref world, camera, target, {0, 0, 0, 1})
    let maps         = ref virtual.shadows.virtual
    let held         = ref virtual.frameSlots[virtual.frameSlot]
    var finest       = Swag.U32.Max
    var coarsest     = 0_u32
    var finestError:   f32
    var coarsestError: f32
    var clusterPages = 0_u32
    var coarser      = 0_u32
    for group in maps.groups
    {
        let texel    = Prism.VirtualShadowMaps.levelTexel(ref maps.lights[group.light], group.level)
        var error    = 0_f32
        var clusters = 0_u32
        for key in held.shadowKeys[group.view * 3]
        {
            // The casters follow the draws of the camera, and keep their state apart from theirs.
            let draw  = key & Prism.Renderer.DrawIndexMask
            let level = draw < held.pipelines.count ? held.pipelines[draw].level : held.casterDraws[draw - held.pipelines.count].level
            if level != Prism.NoLevel and virtual.meshLevels[level].packed
            {
                clusters += 1
                error    = Math.max(error, virtual.meshLevels[level].error)
            }
        }

        if clusters == 0
        {
            continue
        }

        clusterPages += 1
        if error > texel
        {
            coarser += 1
        }

        if group.level < finest
        {
            finest      = group.level
            finestError = error
        }

        if group.level >= coarsest
        {
            coarsest      = group.level
            coarsestError = error
        }
    }

    // The cascades speckle the waves with faint acne the finer pages do not show: only the
    // pixels darkened by more than a tenth count, and the sharper edges of the pages darken
    // fewer of them.
    let shadowed = differingPixels(expected, open, 24)
    let unlike   = differingPixels(image, open, 24)
    let differs  = differingPixels(image, expected, 48)
    Console.printf("virtual shadows: streamed clusters settled after % frames, % pages invalidated by the clusters that came, % pages, % levels drawn again with clusters, levels % to % of errors % to %, % with a cluster coarser than a texel; % pixels shadowed by the cascades, % by the pages, % differ\n",
                   settled.frames,
                   settled.invalidated,
                   stats.requested,
                   clusterPages,
                   finest,
                   coarsest,
                   finestError,
                   coarsestError,
                   coarser,
                   shadowed,
                   unlike,
                   differs)
    Swag.require(clusterPages > 1 and finest < coarsest and finestError < coarsestError, "the page slots of finer levels do not cast finer clusters")
    Swag.require(shadowed > 500 and Math.abs(cast(f32, unlike) - cast(f32, shadowed)) < 0.25 * shadowed, "the pages shadow the streamed clusters otherwise than the cascades")
    Swag.require(cast(f32, differs) < 0.1 * shadowed, "the pages of the streamed clusters shadow other pixels than the cascades")
}

// A view reports the pages of its virtual shadow maps through its command, as a tool reads them.
#[Swag.TestTag("integration.renderer.vulkan.commands")]
#test
{
    let view = expect Prism.View.open(shaderFallbacks: false)
    defer Prism.View.close(view)
    view.setScene(virtualShadowScene())
    var camera = virtualShadowCamera()
    for _ in 6
    {
        discard expect view.render(camera, VirtualSize, VirtualSize, {0, 0, 0, 1})
    }

    let provider = Prism.ViewCommands{view: view, camera: ref camera,
                                      cameraChanged: func|view, ref camera|()->Prism.CameraChange
                                      {
                                          return {frameRequest: view.request(camera, VirtualSize, VirtualSize, {0, 0, 0, 1})}
                                      }}
    var catalog: Core.Commands.Catalog
    expect provider.register(ref catalog, "main", "Headless View")

    var stats: Prism.VirtualShadowStats
    expect catalog.run("main",
                       Prism.ViewCommands.VirtualShadows.name,
                       receive: func|ref stats|(value) fail
                       {
                           if value is Prism.VirtualShadowStats as result
                           {
                               stats = deref result
                           }
                       })
    Console.printf("virtual shadows: the view's command reads % lights, % pages asked for, % cached, % primed\n",
                   stats.lights,
                   stats.requested,
                   stats.cached,
                   stats.primed)
    Swag.require(stats.lights == 1 and stats.poolPages > 0 and stats.requested > 0, "the view's command reads no virtual shadow page")

    requireError(try catalog.run("main", Prism.ViewCommands.VirtualShadows.name, ["extra: true"]))
    let json = expect Core.Mcp.runTargetCommand(ref catalog, #raw """{"target":"main","name":"prism.view.virtualShadows"}""")
    Swag.require(Utf8.contains(json, "requested") and Utf8.contains(json, "invalidated"))
}
