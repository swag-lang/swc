#global private

using Core, Core.Math

// Returns a renderer of the uploaded `scene`, culling its instances on the GPU when `gpuCulling`
// is set, in two phases against the depth it draws first when `occlusion` is set, with a linear
// output, cooking into `directory`.
func streamingRenderer(gpu: Prism.IDevice, scene: *const Prism.Scene, gpuCulling: bool, occlusion = true, directory: string = "")->Prism.Renderer
{
    var result = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper       = .Clamp
    result.settings.solarSky.enabled = false
    result.settings.shadows.enabled  = false
    result.settings.gpuCulling       = gpuCulling
    result.settings.gpuOcclusion     = occlusion
    expect result.upload(scene)
    return result
}

// Returns the largest channel distance between the center pixel of `image` and `color`.
func centerDistance(image: Pixel.Image, color: [4] u8)->s32
{
    let pixel = image.pixelColor(32, 32)
    let red   = Math.abs(cast(s32, pixel.r) - color[0])
    let green = Math.abs(cast(s32, pixel.g) - color[1])
    let blue  = Math.abs(cast(s32, pixel.b) - color[2])
    return Math.max(red, Math.max(green, blue))
}

// Requires each level of the color texture of image `image` to hold the codes of the color of
// the file level it comes from: `first` is the file level of its level zero.
func requireLevels(gpu: Prism.IDevice, renderer: *Prism.Renderer, image, first, tint: u32)
{
    let texture = renderer.colorTextures[image]
    for level in LevelsFileLevels - first
    {
        let read = expect Prism.readTexture(gpu, {texture, level})
        Swag.require(read.width == cast(s32, LevelsFileSide >> (first + level)))
        let color = levelColor(first + level, tint)
        requireTexel(read, 0, 0, {color[0] / 255.0, color[1] / 255.0, color[2] / 255.0, 1}, 0.002)
    }
}

// Draws frames of `world` seen by `camera` into `target` until the image of square `square` is
// whole and the other holds its tail alone, the loader reads and decodes nothing, and a renderer
// that culls on the GPU measures what it read back, requiring after each frame that the streamed
// images hold at most `budget` bytes of GPU memory.
func drawSquareUntil(renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, budget: u64, square: u32)
{
    var idle = 0_u32
    let draw = func|renderer, world, camera = ref camera, target, budget, square, ref idle|()->bool
    {
        expect renderer.render(world, deref camera, target, {0, 0, 0, 1})
        Swag.require(renderer.imageStreamingStats().resident <= budget, "the streamed images exceed their memory budget")
        let reached = streamed(renderer, square).stage == .Complete and
                      streamed(renderer, 1 - square).resident == 1 and
                      (not renderer.settings.gpuCulling or renderer.viewState.gpuCulling.measured)
        idle = reached and renderer.isStreamingSettled() ? idle + 1 : 0
        return idle >= renderer.frames.count() + 2
    }

    Threading.waitUntil("the streamed images settle", draw)
}

// Requires `renderer` to have culled its camera's instances on the GPU in its last frame, and to
// have drawn none of them on the CPU; with `measured`, the streaming measures them from what the
// GPU read back.
func requireCulledOnGpu(renderer: *Prism.Renderer, what: string, measured: bool)
{
    let culling = ref renderer.viewState.gpuCulling
    Swag.require(culling.instanced and culling.buckets.count > 0, Format.toString("%: the GPU culls no instance while streaming", what))
    Swag.require(culling.measured == measured, Format.toString("%: the streaming measures what the GPU read back: %", what, culling.measured))
    for item in renderer.recordedDraws.items
    {
        Swag.require(not renderer.cullPrimitives[item.primitive], Format.toString("%: the CPU still draws an instance the GPU culls", what))
    }
}

// Under a memory budget that holds both tails and one level zero, a renderer that culls its
// instances on the GPU, in two phases when `occlusion` is set, gives level zero to the image the
// camera sees, from the demand the GPU measures of the instances it keeps and reads back, as one
// that culls on the CPU does: as the camera turns from one square to the other and back, both
// settle on the same resident levels of each image, and draw the same frame.
func compareImageStreaming(gpu: Prism.IDevice, occlusion: bool)
{
    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
    }

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var scene = texturedSquares(2, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    addImageFile(ref scene, first)
    addImageFile(ref scene, second)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    let budget = 2 * 87_380_u64 + 262_144 + 4096
    var cpu    = streamingRenderer(gpu, ref scene, false)
    var onGpu  = streamingRenderer(gpu, ref scene, true, occlusion)
    let renderers: [2] *Prism.Renderer = [ref cpu, ref onGpu]
    for renderer in renderers
    {
        renderer.setImageMemoryBudget(budget)
    }

    let squares: [3] u32 = [0, 1, 0]
    for square, step in squares
    {
        var camera: Prism.OrbitCamera
        camera.fit(squareBounds(square))
        var frames: [2] Pixel.Image
        for renderer, index in renderers
        {
            drawSquareUntil(renderer, ref world, camera, target, budget, square)
            frames[index] = expect Prism.readTarget(gpu, target)
        }

        requireCulledOnGpu(ref onGpu, "images", true)
        Swag.require(centerDistance(frames[1], levelColor(0, square)) <= 2, Format.toString("step %: the GPU-culled square does not show level zero", step))
        Swag.require(frames[0].pixels.toSlice() == frames[1].pixels.toSlice(), Format.toString("step %: the frames differ", step))
        for image in 2
        {
            let expected = streamed(ref cpu, cast(u32, image))
            let actual   = streamed(ref onGpu, cast(u32, image))
            Swag.require(actual.resident == expected.resident and actual.stage == expected.stage,
                         Format.toString("step %, image %: level % resident from the GPU's demand, % from the CPU's", step, image, actual.resident, expected.resident))
        }

        requireLevels(gpu, ref onGpu, square, 0, square)
        requireLevels(gpu, ref onGpu, 1 - square, 1, 1 - square)
    }

    Swag.require(onGpu.imageStreamingStats().evicted == cpu.imageStreamingStats().evicted)
    Swag.require(onGpu.viewState.gpuCulling.instanceSecond == occlusion)
}

// Images stream from the demand the GPU measures of the instances it culls, against the frustum
// alone and in two phases, to the levels the CPU's demand gives them.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    compareImageStreaming(device, false)
    compareImageStreaming(device, true)
}

// Tiny instances collectively carry enough coverage to affect streaming priority.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const TinyInstances = 30_000_u32
    const FullInstances = 384_u32
    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var scene = texturedSquares(2, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .Nearest})
    addImageFile(ref scene, first)
    addImageFile(ref scene, second)
    scene.nodes.clear()
    scene.roots.clear()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let tiny = Matrix4x4.createScale({0.002, 0.002, 0.002})
    let full = Matrix4x4.createScale({32, 32, 32})
    for _ in TinyInstances
    {
        discard world.add(0, tiny)
    }

    for _ in FullInstances
    {
        discard world.add(1, full)
    }

    var camera: Prism.OrbitCamera
    camera.fit(squareBounds(0))
    var cpu   = streamingRenderer(gpu, ref scene, false, false)
    var onGpu = streamingRenderer(gpu, ref scene, true, false)
    cpu.settings.samples = 1
    onGpu.settings.samples = 1
    expect cpu.render(ref world, camera, target, {})
    let cpuPlan = unwrap (unwrap cpu.imageStreaming).planner
    let cpuDemand = cpuPlan.sampleFrame == cpuPlan.demandFrame ? cpuPlan.sample.toSlice() : cpuPlan.demand.toSlice()
    let expected = cpuDemand[0].coverage
    Swag.require(expected > 0.02 and expected < 0.2 and cpuDemand[1].coverage == 1)

    let culling = ref onGpu.viewState.gpuCulling
    Threading.waitUntil("instance streaming coverage is read back", func|renderer = ref onGpu, world = ref world, camera = ref camera, target, culling|()->bool
    {
        expect renderer.render(world, deref camera, target, {})
        return culling.measured and culling.demand[0].scale > 0
    })

    // Reading the frame slot and applying its demand are separate steps.
    expect onGpu.render(ref world, camera, target, {})
    let gpuPlan = unwrap (unwrap onGpu.imageStreaming).planner
    let gpuDemand = gpuPlan.sampleFrame == gpuPlan.demandFrame ? gpuPlan.sample.toSlice() : gpuPlan.demand.toSlice()
    let actual = gpuDemand[0].coverage
    Console.printf("instance coverage: % tiny placements, CPU %, GPU raw %, applied %, % overlapping full views\n",
                   TinyInstances, expected, culling.demand[0].coverage, actual, culling.demand[1].coverage)
    Swag.require(Math.abs(culling.demand[0].coverage - expected) <= expected * 0.02,
                 "the GPU discarded coverage that the CPU uses for streaming")
    Swag.require(Math.abs(actual - expected) <= expected * 0.02,
                 "the image planner lost the coverage from GPU feedback")
    Swag.require(culling.demand[1].coverage == cast(f32, FullInstances), "the accumulation lost a carry")
}

// A sparse view reads back only the primitives whose instances contributed demand.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Catalog = 1024_u32
    const Visible = 2_u32
    let image = writeLevelsFile(0)
    defer catch File.delete(image.toString())
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var scene = texturedSquares(1, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .Nearest})
    addImageFile(ref scene, image)
    let prototype = scene.meshes[0]
    for _ in Catalog - 1
    {
        scene.meshes.add(prototype)
    }

    scene.nodes.clear()
    scene.roots.clear()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var instances: Array!{Prism.InstanceHandle}
    for mesh in Catalog
    {
        let x = mesh < Visible ? 0.0_f32 : 20.0 + cast(f32, mesh)
        instances.add(world.add(mesh, Matrix4x4.createTranslation({x, 0, 0})))
    }

    var camera: Prism.OrbitCamera
    camera.fit(squareBounds(0))
    var renderer = streamingRenderer(gpu, ref scene, true)
    renderer.settings.samples = 1
    let culling = ref renderer.viewState.gpuCulling
    // Demand can arrive before the asynchronous draw pipelines, when there is no bucket
    // to occlude yet. Keep two-phase culling for a full set of slots before checking its readback.
    var twoPhaseFrames = 0_u32
    Threading.waitUntil("the sparse view reads back two-phase instance demand", func|renderer = ref renderer, world = ref world, camera = ref camera, target, culling, ref twoPhaseFrames|()->bool
    {
        expect renderer.render(world, deref camera, target, {})
        twoPhaseFrames = culling.measured and culling.instanceSecond ? twoPhaseFrames + 1 : 0
        return twoPhaseFrames >= renderer.frames.count() + 2
    })

    var contributed = 0_u32
    for sample in culling.demand where sample.scale > 0
    {
        contributed += 1
    }

    Swag.require(culling.instanceSecond)
    let readbackBytes = culling.demandReadbackBytes
    Console.printf("sparse demand: % of % primitives visible, % records scanned, % bytes read back\n",
                   contributed, Catalog, culling.demand.count, readbackBytes)
    Swag.require(contributed == Visible)
    Swag.require(culling.demand.count == Visible, "the GPU read back records with zero demand")
    Swag.require(readbackBytes == 36 and culling.demand[0].primitive == 0 and culling.demand[1].primitive == 1)

    // Make the entire catalog visible. Read its first compact measurement, then the dense
    // measurement the renderer switches to when it sees that the view is full.
    renderer.settings.gpuOcclusion = false
    for instance in instances
    {
        world.setTransform(instance, Matrix4x4.createScale({0.01, 0.01, 0.01}))
    }

    Threading.waitUntil("the formerly sparse view reads back the full catalog", func|renderer = ref renderer, world = ref world, camera = ref camera, target, culling|()->bool
    {
        expect renderer.render(world, deref camera, target, {})
        return culling.measured and culling.demand.count == Catalog and culling.demandReadbackBytes == (1 + 4 * Catalog) * 4
    })
    let compact = culling.demand
    Threading.waitUntil("the full view switches back to the dense copy", func|renderer = ref renderer, world = ref world, camera = ref camera, target, culling|()->bool
    {
        expect renderer.render(world, deref camera, target, {})
        return culling.measured and culling.demand.count == Catalog and culling.demandReadbackBytes == Catalog * 12
    })
    Console.printf("dense demand: % records, % bytes read back\n", culling.demand.count, culling.demandReadbackBytes)
    for sample, index in culling.demand
    {
        Swag.require(sample.primitive == index and sample.scale > 0)
        Swag.require(sample.primitive == compact[index].primitive and sample.scale == compact[index].scale and
                     sample.coverage == compact[index].coverage, "compact and dense readback disagree")
    }
}

// Returns two squares that stream their images, the second hidden behind the first, which is
// twice as large, and a camera that frames the first.
func hiddenSquare(first, second: String)->struct {scene: Prism.Scene, camera: Prism.OrbitCamera}
{
    var result: #returntype
    result.scene = texturedSquares(2, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    result.scene.nodes[0].scale       = {2, 2, 1}
    result.scene.nodes[1].translation = {0, 0, -1}
    addImageFile(ref result.scene, first)
    addImageFile(ref result.scene, second)
    result.camera.fit(squareBounds(0))
    return result
}

// Draws frames until the image of the front square is whole, the loader reads and decodes
// nothing, a renderer that culls on the GPU measures what it read back and the streaming depth
// of the view can hide draws, then a few more frames, and returns the last frame.
func drawHiddenSquare(gpu: Prism.IDevice, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle)->Pixel.Image
{
    drawViewUntil(renderer, world, camera, target, Swag.U64.Max, func(renderer: *Prism.Renderer)->bool
    {
        return streamed(renderer, 0).stage == .Complete and
               renderer.viewState.occlusion.usable and
               (not renderer.settings.gpuCulling or renderer.viewState.gpuCulling.measured)
    })

    for _ in 4
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect Prism.readTarget(gpu, target)
}

// A square hidden behind another loses the demand of its image when the streaming depth of a
// renderer that culls on the CPU hides its draw, and when the GPU culls in two phases, where
// the depth pyramid hides its instance from both phases, which measure only what they keep.
// Against the frustum alone, the GPU measures every instance in the frustum: the hidden square
// keeps the demand of its image, which may then stream finer levels than the CPU path keeps.
// The frames are the same.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().sampledDepth or not gpu.features().storageTextures
    {
        reportSkippedCase()
        return
    }

    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
    }

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var squares = hiddenSquare(first, second)
    var world: Prism.RenderWorld
    world.extract(ref squares.scene)

    var cpu       = streamingRenderer(gpu, ref squares.scene, false)
    var occluding = streamingRenderer(gpu, ref squares.scene, true, true)
    var frustum   = streamingRenderer(gpu, ref squares.scene, true, false)
    let renderers: [3] *Prism.Renderer = [ref cpu, ref occluding, ref frustum]
    var frames:    [3] Pixel.Image
    for renderer, index in renderers
    {
        renderer.settings.samples = 1
        frames[index] = drawHiddenSquare(gpu, renderer, ref world, squares.camera, target)
    }

    requireCulledOnGpu(ref occluding, "two phases", true)
    requireCulledOnGpu(ref frustum, "frustum", true)
    let hidden = ref occluding.viewState.gpuCulling.demand
    let shown  = ref frustum.viewState.gpuCulling.demand
    Console.printf("hidden square: CPU demand % (% draws hidden), GPU in two phases % (scale %), GPU against the frustum % (scale %)\n",
                   streamed(ref cpu, 1).demand,
                   cpu.viewState.occlusion.hidden,
                   streamed(ref occluding, 1).demand,
                   hidden[1].scale,
                   streamed(ref frustum, 1).demand,
                   shown[1].scale)
    Swag.require(cpu.viewState.occlusion.hidden > 0 and streamed(ref cpu, 1).demand == Prism.UnseenDemand, "the streaming depth of the CPU path does not hide the square")
    Swag.require(occluding.viewState.gpuCulling.instanceSecond and not frustum.viewState.gpuCulling.instanceSecond)
    Swag.require(hidden[0].scale > 0 and hidden[1].scale == 0, "the GPU measures a hidden instance in two phases")
    Swag.require(streamed(ref occluding, 1).demand == Prism.UnseenDemand)
    Swag.require(shown[0].scale > 0 and shown[1].scale > 0, "the GPU does not measure a hidden instance against the frustum alone")
    Swag.require(streamed(ref frustum, 1).demand > Prism.UnseenDemand)
    Swag.require(streamed(ref cpu, 0).demand == streamed(ref occluding, 0).demand and streamed(ref cpu, 0).demand == streamed(ref frustum, 0).demand, "the visible square's demand differs")
    Swag.require(frames[0].pixels.toSlice() == frames[1].pixels.toSlice() and frames[0].pixels.toSlice() == frames[2].pixels.toSlice(), "the frames differ")
}

// The demand the GPU measured is read back by the frame that next takes its frame slot, and only
// when the culling filter and the primitives are those it was measured with: after the filter
// changes, the next frame streams without it, and the frames after measure again. A readback of
// another count of primitives is dropped as well, and read only once either way.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
    }

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var scene = texturedSquares(2, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    addImageFile(ref scene, first)
    addImageFile(ref scene, second)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.fit(squareBounds(0))

    var renderer = streamingRenderer(gpu, ref scene, true)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Prism.Renderer)->bool => streamed(renderer, 0).stage == .Complete and renderer.viewState.gpuCulling.measured)
    Swag.require(renderer.viewState.gpuCulling.measured)

    // A new culling filter: the demand the frames in flight measured with the old one is dropped.
    let revision = renderer.cullRevision
    renderer.refreshCullEligibility()
    Swag.require(renderer.cullRevision != revision)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.viewState.gpuCulling.instanced and not renderer.viewState.gpuCulling.measured, "a frame reads back the demand measured with another culling filter")
    var frames = 1_u32
    while not renderer.viewState.gpuCulling.measured and frames < 16
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        frames += 1
    }

    Console.printf("stale demand: measured again % frames after the culling filter changed\n", frames)
    Swag.require(renderer.viewState.gpuCulling.measured and frames <= renderer.frameSlots.count + 1, "the GPU does not measure again after the culling filter changed")

    // A readback of another count of primitives is dropped, and the slot holds no demand after.
    renderer.finishFrames()
    var slot = Swag.U32.Max
    for buffer, index in renderer.viewState.gpuCulling.buffers where buffer.demandPrimitives
    {
        slot = cast(u32, index)
        break
    }

    Swag.require(slot != Swag.U32.Max, "no frame slot holds a measured demand")
    expect renderer.viewState.gpuCulling.readDemand(gpu, slot, renderer.cullRevision, renderer.primitives.count + 1)
    Swag.require(not renderer.viewState.gpuCulling.measured and renderer.viewState.gpuCulling.buffers[slot].demandPrimitives == 0, "a demand measured for another count of primitives is read")
    expect renderer.viewState.gpuCulling.readDemand(gpu, slot, renderer.cullRevision, renderer.primitives.count)
    Swag.require(not renderer.viewState.gpuCulling.measured, "a demand is read back twice")
}

// A picking frame culls on the CPU, which draws the instances the GPU culls in the other frames:
// it hits the square in front, and the next frame culls on the GPU again and draws the same
// image as before it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
    }

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var squares = hiddenSquare(first, second)
    var world: Prism.RenderWorld
    world.extract(ref squares.scene)
    var renderer = streamingRenderer(gpu, ref squares.scene, true)
    renderer.settings.samples = 1
    let before = drawHiddenSquare(gpu, ref renderer, ref world, squares.camera, target)
    requireCulledOnGpu(ref renderer, "before picking", true)

    let picked = expect renderer.renderPicking(ref world, squares.camera, target, {})
    let hit    = picked.hit(32, 32)
    Swag.require(hit.instance == world.instanceOf(0), "the picking frame does not hit the square in front")
    Swag.require(not renderer.viewState.gpuCulling.instanced, "the picking frame culls on the GPU")
    var drawn = 0
    for item in renderer.recordedDraws.items where renderer.cullPrimitives[item.primitive]
    {
        drawn += 1
    }

    Swag.require(drawn > 0, "the picking frame does not draw on the CPU the instances the GPU culls")

    expect renderer.render(ref world, squares.camera, target, {0, 0, 0, 1})
    requireCulledOnGpu(ref renderer, "after picking", renderer.viewState.gpuCulling.measured)
    let after = expect Prism.readTarget(gpu, target)
    Swag.require(after.pixels.toSlice() == before.pixels.toSlice(), "the frame after picking differs")
}

// Draws frames of `world` through `camera` into `target` until the streamed meshes settle and a
// settled run of frames loads and releases no cluster, then a few more frames, and returns the
// last frame.
func drawSettled(gpu: Prism.IDevice, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle)->Pixel.Image
{
    drawClustersUntil(renderer, world, camera, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().residentRegions > 0)
    for _ in 4
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect Prism.readTarget(gpu, target)
}

// Returns the instances the cubes' bucket of the last frame of `renderer` drew, read back from
// its culled buffer: the count of its first list, then of its second list.
func culledCubes(gpu: Prism.IDevice, renderer: *Prism.Renderer, bucket: Prism.CullBucket)->u32
{
    let culled   = renderer.viewState.gpuCulling.captured()
    let cut      = ref renderer.viewState.gpuCulling.cut
    let size     = cut.buffer.capacity * 4
    let readback = expect gpu.createBuffer(Prism.BufferDesc{size: size, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    var commands: Prism.CommandList
    commands.barrier(Prism.Barrier.ofBuffer(culled.buffer, .AnyRead, .CopySource))
    commands.copyBuffer(culled.buffer, 0, readback, 0, size)
    commands.barrier(Prism.Barrier.ofBuffer(culled.buffer, .CopySource, .AnyRead))
    let lists: [1] *const Prism.CommandList = [ref commands]
    let ticket = expect gpu.submit(Prism.SubmitDesc{lists: lists})
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, size)
    let bytes = expect gpu.mapBuffer(readback)
    let words = cast([*] const u32, bytes.buffer)
    return words[bucket.arguments + 1] + words[bucket.secondArguments + 1]
}

// Returns the waves of `writeWavesDocument`, streamed from `path`, with four small cubes over
// them, which do not stream, and the mesh of the cubes.
func wavesAndCubes(path: string)->struct {scene: Prism.Scene, mesh: u32}
{
    var result: #returntype
    result.scene = expect Prism.Scene.load(path, {deferMeshBuffers: true})
    let cube = screenCube()
    result.mesh = cast(u32, result.scene.meshes.count)
    var primitive = cube.meshes[0].primitives[0]
    primitive.material = cast(u32, result.scene.materials.count)
    result.scene.materials.add(Prism.Material{baseColor: {0.9, 0.4, 0.2, 1}})
    var cubes: Prism.Mesh
    cubes.primitives.add(#move primitive)
    result.scene.meshes.add(#move cubes)
    for index in 4
    {
        let node = cast(u32, result.scene.nodes.count)
        result.scene.nodes.add(Prism.Node{translation: {cast(f32, index % 2) * 0.04 - 0.02, 0.04, cast(f32, index / 2) * 0.04 - 0.02}, scale: {0.015, 0.015, 0.015}, mesh: result.mesh})
        result.scene.roots.add(node)
    }

    return result
}

// Returns a renderer of `scene` that streams its meshes from the packs it cooks into `directory`
// at full detail, culling and cutting on the GPU when `gpuCulling` is set, through the visibility
// buffer when `visibility` is set, rasterizing its small triangles in compute when `software` is.
func wavesRenderer(gpu: Prism.IDevice, scene: *const Prism.Scene, directory: string, gpuCulling: bool, visibility = false, software = false)->Prism.Renderer
{
    var result = streamingRenderer(gpu, scene, gpuCulling, directory: directory)
    result.settings.visibilityBuffer = visibility
    result.settings.softwareRaster   = software
    result.settings.samples          = visibility ? 1 : result.settings.samples
    result.setMeshLevelError(0)
    result.setMeshLevelFade(0)
    return result
}

// Requires the frame of `renderer` to have cut the waves' clusters and culled the cubes on the GPU
// in two phases, the cubes in one bucket of their own after those of the cut, its clusters and
// its classic levels, which drew some of them, and to have drawn no cube on the CPU.
func requireCutAndCulled(gpu: Prism.IDevice, renderer: *Prism.Renderer, mesh: u32, what: string)
{
    let culling = ref renderer.viewState.gpuCulling
    Swag.require(culling.clusters and culling.instanceSecond, Format.toString("%: the GPU does not cut clusters and cull instances in two phases", what))
    requireCulledOnGpu(renderer, what, false)
    var cubes = 0
    for bucket, index in culling.buckets where bucket.chunk == Prism.ClusterPagePool.NoChunk and bucket.level == Prism.NoLevel
    {
        Swag.require(bucket.primitive == renderer.meshFirst[mesh] and index == culling.buckets.count - 1, Format.toString("%: the instance bucket is not the cubes' after the cut", what))
        Swag.require(culledCubes(gpu, renderer, bucket) > 0, Format.toString("%: the GPU kept no cube", what))
        cubes += 1
    }

    Swag.require(cubes == 1, Format.toString("%: % buckets of instances beside the cut", what, cubes))
}

// A frame that streams a dense mesh cluster by cluster cuts its hierarchy on the GPU and culls
// the instances of the meshes that do not stream on the GPU beside it, into the same culled
// buffer, in two phases: the frame equals the one a renderer that culls and cuts on the CPU
// draws. Through the visibility buffer, whose texels name the clusters of the cut and the
// instances after them, the frame matches the CPU's and the forward frame of the GPU, and stays
// the same with its small triangles rasterized in compute. The clusters stream from the demand
// the cut reads back; the streamed primitives stay CPU draws, whose levels the CPU measures.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().indirectCount
    {
        Console.printf("gpu streaming: no indirect draws with a count, nothing to compare\n")
        return
    }

    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path   = writeWavesDocument(ref files, 144, 0.025)
    var waves  = wavesAndCubes(path.toString())
    let camera = Prism.OrbitCamera{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    var world: Prism.RenderWorld
    world.extract(ref waves.scene)

    var cpu      = wavesRenderer(gpu, ref waves.scene, directory.toString(), false)
    var onGpu    = wavesRenderer(gpu, ref waves.scene, directory.toString(), true)
    let expected = drawSettled(gpu, ref cpu, ref world, camera, target)
    let image    = drawSettled(gpu, ref onGpu, ref world, camera, target)
    let cpuStats = cpu.meshStreamingStats()
    let gpuStats = onGpu.meshStreamingStats()
    Console.printf("gpu streaming: % clusters and % levels resident from the GPU's cut, % and % from the CPU's\n", gpuStats.residentRegions, gpuStats.residentLevels, cpuStats.residentRegions, cpuStats.residentLevels)
    Swag.require(cpuStats.drawnRegions > 0, "the CPU draws no cluster: the test shows nothing")
    Swag.require(gpuStats.residentRegions > 0, "no cluster streams from the GPU's cut")
    requireCutAndCulled(gpu, ref onGpu, waves.mesh, "forward")
    Swag.require(image.pixels.toSlice() == expected.pixels.toSlice(), "the frame that cuts and culls on the GPU differs from the CPU's")

    if not gpu.features().primitiveIds
    {
        reportSkippedCase()
        return
    }

    var cpuBuffer = wavesRenderer(gpu, ref waves.scene, directory.toString(), false, true)
    let buffered  = drawSettled(gpu, ref cpuBuffer, ref world, camera, target)
    var forward   = wavesRenderer(gpu, ref waves.scene, directory.toString(), true)
    forward.settings.samples = 1
    let shaded   = drawSettled(gpu, ref forward, ref world, camera, target)
    var visible  = wavesRenderer(gpu, ref waves.scene, directory.toString(), true, true)
    let resolved = drawSettled(gpu, ref visible, ref world, camera, target)
    requireCutAndCulled(gpu, ref visible, waves.mesh, "visibility buffer")
    Swag.require(livePasses(ref visible, "visibility") == 1 and livePasses(ref visible, "depth prepass") == 0)

    // The classic levels the camera's gates choose are shaded by the forward pass, as the CPU's
    // draws of a level are.
    for bucket in visible.viewState.gpuCulling.buckets where bucket.level == Prism.NoLevel
    {
        Swag.require(bucket.resolve != Prism.PipelineCache.Missing, "a bucket is not resolved")
    }

    let againstCpu     = pixelDifference(buffered, resolved)
    let againstForward = pixelDifference(shaded, resolved)
    Console.printf("gpu streaming through the visibility buffer: % pixels differ from the CPU's by at most % codes, % from the forward frame by at most %\n",
                   againstCpu.pixels,
                   againstCpu.largest,
                   againstForward.pixels,
                   againstForward.largest)
    Swag.require(againstCpu.largest <= 4 and againstCpu.pixels * 200 <= 96 * 96)
    // The resolve lights from the stored surface, which may round a channel one code away from forward.
    Swag.require(againstForward.largest <= 1 or (againstForward.largest <= 4 and againstForward.pixels * 200 <= 96 * 96))

    let features = gpu.features()
    if not features.fragmentInt64Atomics or not features.compute
    {
        return
    }

    var software   = wavesRenderer(gpu, ref waves.scene, directory.toString(), true, true, true)
    let rasterized = drawSettled(gpu, ref software, ref world, camera, target)
    requireCutAndCulled(gpu, ref software, waves.mesh, "software raster")
    Swag.require(livePasses(ref software, "visibility raster") == 1)
    Swag.require(pixelDifference(resolved, rasterized).pixels == 0, "the frame rasterized in compute differs from the hardware buffer")
}

// Returns how many pixels of `a` and `b` differ, and the largest difference of one channel.
func pixelDifference(a, b: Pixel.Image)->struct {pixels: u32, largest: s32}
{
    var result: #returntype
    for y in a.height
    {
        for x in a.width
        {
            let left  = a.pixelColor(x, y)
            let right = b.pixelColor(x, y)
            let most  = Math.max(Math.abs(cast(s32, left.r) - right.r), Math.max(Math.abs(cast(s32, left.g) - right.g), Math.abs(cast(s32, left.b) - right.b)))
            if most
            {
                result.pixels  += 1
                result.largest = Math.max(result.largest, most)
            }
        }
    }

    return result
}

// A camera that jumps to another part of the world cannot reuse its former demand.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var scene = texturedSquares(3, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .Nearest})
    for image in 3
    {
        addImageFile(ref scene, writeLevelsFile(cast(u32, image)))
    }
    defer
    {
        for file in scene.imageFiles
        {
            catch File.delete(file.path.toString())
        }
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    let first  = expect gpu.createTarget({width: 64, height: 64})
    let second = expect gpu.createTarget({width: 64, height: 64})
    let larger = expect gpu.createTarget({width: 256, height: 256})
    defer gpu.destroyTarget(larger)
    defer gpu.destroyTarget(second)
    defer gpu.destroyTarget(first)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var renderer = streamingRenderer(gpu, ref scene, true, false)
    renderer.settings.samples = 1
    var requests: [2] Prism.RenderView = [
        {view: renderer.createView(), target: first,  settings: renderer.settings},
        {view: renderer.createView(), target: second, settings: renderer.settings}]
    requests[0].camera.fit(squareBounds(0))
    requests[1].camera.fit(squareBounds(1))
    let plan = unwrap (unwrap renderer.imageStreaming).planner
    Threading.waitUntil("both views have GPU image demand", func|renderer = ref renderer, world = ref world, requests = ref requests, plan|()->bool
    {
        expect renderer.renderViews(world, deref requests)
        return plan.demand[0].frame == plan.demandFrame and plan.demand[1].frame == plan.demandFrame
    })

    // Fill each readback slot with the old pose.
    for _ in renderer.frames.count() + 1
    {
        expect renderer.renderViews(ref world, requests)
    }
    requests[0].camera.fit(squareBounds(2))
    expect renderer.renderViews(ref world, requests)
    Console.printf("cut image coverage: old %, fixed %, new %\n",
                   plan.demand[0].frame == plan.demandFrame ? plan.demand[0].coverage : 0,
                   plan.demand[1].frame == plan.demandFrame ? plan.demand[1].coverage : 0,
                   plan.demand[2].frame == plan.demandFrame ? plan.demand[2].coverage : 0)
    Swag.require(plan.demand[1].frame == plan.demandFrame, "the fixed camera lost its valid demand")
    Swag.require(plan.demand[0].frame != plan.demandFrame, "the cut camera replayed demand from its old pose")

    // The last submission can refresh both cameras without having to draw again.
    renderer.finishFrames()
    Threading.waitUntil("idle service reads the new pose", func|renderer = ref renderer, plan|()->bool
    {
        discard expect renderer.serviceStreaming(true)
        let demand = plan.sampleFrame == plan.demandFrame ? plan.sample.toSlice() : plan.demand.toSlice()
        return demand[2].frame == plan.demandFrame
    })
    let afterCut = plan.sampleFrame == plan.demandFrame ? plan.sample.toSlice() : plan.demand.toSlice()
    Swag.require(afterCut[1].frame == plan.demandFrame and afterCut[0].frame != plan.demandFrame)
    let beforeResize = afterCut[2].scale

    for _ in renderer.frames.count() + 1
    {
        expect renderer.renderViews(ref world, requests)
    }
    requests[0].target = larger
    expect renderer.renderViews(ref world, requests)
    Swag.require(plan.demand[2].frame != plan.demandFrame, "the resized view replayed its small-target demand")
    Swag.require(plan.demand[1].frame == plan.demandFrame, "resizing one view discarded its neighbor")

    renderer.finishFrames()
    Threading.waitUntil("idle service reads the larger extent", func|renderer = ref renderer, plan|()->bool
    {
        discard expect renderer.serviceStreaming(true)
        let demand = plan.sampleFrame == plan.demandFrame ? plan.sample.toSlice() : plan.demand.toSlice()
        return demand[2].frame == plan.demandFrame
    })
    let resized = plan.sampleFrame == plan.demandFrame ? plan.sample.toSlice() : plan.demand.toSlice()
    Console.printf("resized image log2 scale: % to %\n", beforeResize, resized[2].scale)
    Swag.require(Math.abs(resized[2].scale - beforeResize - 2) < 0.001 and resized[1].frame == plan.demandFrame)
}

// Out-of-date page feedback is discarded only for the camera that moved.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().indirectCount
    {
        return
    }

    var files = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = writeWavesDocument(ref files, 144, 0.025)
    var scene = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    let prototype = scene.meshes[0]
    scene.meshes.add(prototype)

    let first  = expect gpu.createTarget({width: 96, height: 96})
    let second = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(second)
    defer gpu.destroyTarget(first)
    scene.nodes.clear()
    scene.roots.clear()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    discard world.add(0, Matrix4x4.createTranslation({}))
    discard world.add(1, Matrix4x4.createTranslation({40, 0, 0}))

    var renderer = wavesRenderer(gpu, ref scene, directory.toString(), true)
    renderer.settings.samples = 1
    let a = Prism.OrbitCamera{target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    var b = a
    b.target.x = 40
    var requests: [2] Prism.RenderView = [
        {view: renderer.createView(), camera: a, target: first,  settings: renderer.settings},
        {view: renderer.createView(), camera: b, target: second, settings: renderer.settings}]
    let left  = unwrap renderer.stateOf(requests[0].view)
    let right = unwrap renderer.stateOf(requests[1].view)
    let streaming = unwrap renderer.meshStreaming
    Threading.waitUntil("both cameras measure GPU page demand", func|renderer = ref renderer, world = ref world, requests = ref requests, left, right, streaming|()->bool
    {
        expect renderer.renderViews(world, deref requests)
        var mask = 0_u32
        for load in streaming.clusterDemand
        {
            mask |= 1_u32 << load.mesh
        }
        return mask == 3 and left.gpuCulling.cutDeclared and right.gpuCulling.cutDeclared
    })

    for _ in renderer.frames.count() + 1
    {
        expect renderer.renderViews(ref world, requests)
    }
    requests[0].camera.target.x = -40
    expect renderer.renderViews(ref world, requests)
    var oldPages, fixedPages: u32
    for load in streaming.clusterDemand
    {
        oldPages += load.mesh == 0 ? 1 : 0
        fixedPages += load.mesh == 1 ? 1 : 0
    }
    Console.printf("cluster page demand after cut: % former-view pages, % fixed-view pages\n", oldPages, fixedPages)
    Swag.require(oldPages == 0 and fixedPages > 0, "the cluster feedback does not follow the producing view")
}

// A morph, a rigid translation track and a direct placement edit all uncover the same
// streamed draw at a fixed camera. Its first visible frame must measure demand.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().sampledDepth or not gpu.features().storageTextures
    {
        reportSkippedCase()
        return
    }

    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
    }

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var squares = hiddenSquare(first, second)
    let front = ref squares.scene.meshes[0]
    var offset: Prism.MorphTarget
    for _ in front.primitives[0].positions.count
    {
        offset.positions.add(Vector3{8, 0, 0})
    }

    front.primitives[0].targets.add(#move offset)
    front.weights.add(0)
    var translation: Prism.AnimationSampler
    translation.components = 3
    translation.times.add([0.0_f32, 1])
    translation.values.add([0.0_f32, 0, 0, 16, 0, 0])
    var clip: Prism.Animation
    clip.samplers.add(#move translation)
    clip.channels.add({target: 0, path: .Translation, sampler: 0})
    squares.scene.animations.add(#move clip)

    var world: Prism.RenderWorld
    world.extract(ref squares.scene)
    let panel = world.instanceOf(0)
    let depthCamera = squares.camera
    var renderer = streamingRenderer(gpu, ref squares.scene, false, false)
    renderer.settings.samples = 1
    discard drawHiddenSquare(gpu, ref renderer, ref world, depthCamera, target)
    Swag.require(renderer.viewState.occlusion.usable and renderer.viewState.occlusion.hidden == 1)

    let initialDepth = world.depthRevision
    world.setMorphWeights(panel, [0.0_f32])
    expect renderer.render(ref world, depthCamera, target, {})
    Swag.require(world.depthRevision == initialDepth and renderer.viewState.occlusion.hidden == 1)

    func requireUncovered(renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera,
                          target: Prism.TargetHandle, previousDepth: u64, motion: string)
    {
        expect renderer.render(world, camera, target, {})
        let plan = unwrap (unwrap renderer.imageStreaming).planner
        let current = plan.demand[1].frame == plan.demandFrame
        Console.printf("%: depth revision % to %, % draw(s) hidden, uncovered draw demanded %\n",
                       motion, previousDepth, world.depthRevision, renderer.viewState.occlusion.hidden, current)
        Swag.require(world.depthRevision != previousDepth and current and renderer.viewState.occlusion.hidden == 0,
                     "historical depth still suppresses demand from the uncovered draw")
    }

    world.setMorphWeights(panel, [1.0_f32])
    requireUncovered(ref renderer, ref world, depthCamera, target, initialDepth, "morph")

    world.setMorphWeights(panel, [0.0_f32])
    let rig = Prism.AnimationRig.create(ref squares.scene)
    var pose = Prism.AnimationInstance.create(ref rig)
    pose.bind(ref world)
    pose.players.add(Prism.AnimationPlayer{clip: 0, looping: false})
    pose.evaluate(ref world)
    discard drawHiddenSquare(gpu, ref renderer, ref world, depthCamera, target)
    Swag.require(renderer.viewState.occlusion.hidden == 1)

    let beforeTrack = world.depthRevision
    pose.players[0].time = 1
    pose.evaluate(ref world)
    requireUncovered(ref renderer, ref world, depthCamera, target, beforeTrack, "translation track")

    pose.players[0].time = 0
    pose.evaluate(ref world)
    discard drawHiddenSquare(gpu, ref renderer, ref world, depthCamera, target)
    Swag.require(renderer.viewState.occlusion.hidden == 1)
    let beforePlacement = world.depthRevision
    world.setTransform(panel, Matrix4x4.createTranslation({16, 0, 0}))
    requireUncovered(ref renderer, ref world, depthCamera, target, beforePlacement, "placement")
}
