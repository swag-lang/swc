#global private

using Core, Core.Math

// What the GPU drew of the instances it culled in the last frame of a renderer, read back from
// its culled buffer: one identifier per instance and primitive ([[Prism.DrawItem.id]]), in
// increasing order, and how many of them the second phase of occlusion culling added.
struct OcclusionReadback
{
    drawn:  Array!{u64}
    second: u32
}

func readCulled(gpu: Prism.IDevice, renderer: *Prism.Renderer)->OcclusionReadback
{
    let culled   = renderer.gpuCulling.captured()
    let size     = renderer.gpuCulling.buffers[renderer.gpuCulling.current].outputCapacity * 4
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

    var result: #returntype
    for bucket in culled.buckets
    {
        for index in words[bucket.arguments + 1]
        {
            result.drawn.add(Prism.DrawItem{instance: words[bucket.position + index], primitive: bucket.primitive}.id())
        }

        if renderer.gpuCulling.occludes
        {
            result.second += words[bucket.secondArguments + 1]
        }
    }

    result.drawn.sort()
    return result
}

// Returns how many pixels of `a` and `b` differ.
func differentPixels(a, b: Pixel.Image)->u32
{
    Swag.require(a.width == b.width and a.height == b.height)
    var result = 0_u32
    for y in a.height
    {
        for x in a.width
        {
            if a.pixelColor(x, y).argb != b.pixelColor(x, y).argb
            {
                result += 1
            }
        }
    }

    return result
}

// Returns a renderer of a cube without shadows, which culls on the CPU, on the GPU against the
// frustum alone, or on the GPU in two phases, with `samples` samples, and the screen-space passes
// when `screenSpace` is set.
func occlusionRenderer(gpu: Prism.IDevice, scene: *Prism.Scene, gpuCulling, occlusion, screenSpace: bool, samples: u32)->Prism.Renderer
{
    var result = expect Prism.Renderer.create(gpu, {quality: .Reference})
    result.settings.screenSpace.enabled  = screenSpace
    result.settings.shadows.enabled      = false
    result.settings.exposure             = {0.5}
    result.settings.environmentIntensity = 0
    result.settings.samples              = samples
    result.settings.gpuCulling           = gpuCulling
    result.settings.gpuOcclusion         = occlusion
    expect result.upload(scene)
    return result
}

// Adds a wall at z = 3 and a field of cubes behind it, with a row in front of it, and returns
// the handles of the cubes behind the wall.
func addWallScene(world: *Prism.RenderWorld)->Array!{Prism.InstanceHandle}
{
    discard world.add(0, Matrix4x4.createScale({16, 8, 0.5}).multiplied(Matrix4x4.createTranslation({0, 0, 3})))
    for column in 6
    {
        discard world.add(0, Matrix4x4.createTranslation({cast(f32, column) * 3 - 7.5, -2, 7}))
    }

    var result: #returntype
    for row in 15
    {
        for column in 11
        {
            result.add(world.add(0, Matrix4x4.createTranslation({cast(f32, column) * 2 - 10, cast(f32, (row + column) % 3) - 1, cast(f32, row) * -2})))
        }
    }

    return result
}

// Renders the wall scene along a camera path that uncovers the cubes behind the wall, through
// changes of the world and a cut, with the instances culled on the CPU, on the GPU against the
// frustum, and on the GPU in two phases, and requires the same image from all three at every
// frame. The two phases draw fewer instances once the view has a history, and never one the
// frustum test drops; the cubes a turn of the camera uncovers are drawn by the second phase of
// the frame that uncovers them.
func compareOcclusion(gpu: Prism.IDevice, screenSpace: bool, samples: u32)
{
    var scene     = screenCube()
    var cpu       = occlusionRenderer(gpu, ref scene, false, false, screenSpace, samples)
    var frustum   = occlusionRenderer(gpu, ref scene, true, false, screenSpace, samples)
    var occluding = occlusionRenderer(gpu, ref scene, true, true, screenSpace, samples)
    let renderers: [3] *Prism.Renderer = [ref cpu, ref frustum, ref occluding]
    let target    = expect gpu.createTarget({width: 192, height: 128})
    defer gpu.destroyTarget(target)

    var world: Prism.RenderWorld
    world.extract(ref scene)
    var hidden = addWallScene(ref world)
    var camera = Prism.OrbitCamera{target: {0, 0, 0}, distance: 22, pitch: Angle.fromDegrees(8), sceneRadius: 80}

    let yaws: [12] f32 = [0, 0, 0, 10, 20, 35, 50, 50, 50, 50, 5, 5]
    var fewer          = false
    var uncovered      = false
    for yaw, step in yaws
    {
        let label = Format.toString("screen space %, % samples, step %", screenSpace, samples, step)
        camera.yaw = Angle.fromDegrees(yaw)
        switch step
        {
        // A cube behind the wall moves in front of it, another moves behind, some leave and new
        // ones take their slots.
        case 7:
            world.setTransform(hidden[0], Matrix4x4.createTranslation({-3, 3, 6}))
            world.setTransform(hidden[1], Matrix4x4.createTranslation({0, 0, -12}))
            for index in 20 until 40
            {
                world.remove(hidden[index])
            }

            for index in 10
            {
                discard world.add(0, Matrix4x4.createTranslation({cast(f32, index) * 2 - 9, 4.5, cast(f32, index) * -1.5}))
            }

        // The camera cuts back to the front: the view forgets its visibility.
        case 10:
            occluding.viewState.restart()

        default:
            break
        }

        var images: [3] Pixel.Image
        for index in 3
        {
            expect renderers[index].render(ref world, camera, target, {0.02, 0.02, 0.03, 1})
            images[index] = expect gpu.readTarget(target)
        }

        Swag.require(occluding.gpuCulling.occludes, label)
        let all   = readCulled(gpu, ref frustum)
        let drawn = readCulled(gpu, ref occluding)
        for item in drawn.drawn
        {
            Swag.require(all.drawn.contains(item), Format.toString("%: instance % is drawn outside the frustum", label, item >> 32))
        }

        // Without a history, the first phase draws every instance in the frustum.
        if step == 0 or step == 10
        {
            Swag.require(drawn.drawn.count == all.drawn.count and drawn.second == 0, label)
        }
        else
        {
            fewer = fewer or drawn.drawn.count < all.drawn.count
        }

        uncovered = uncovered or drawn.second > 0
        Console.printf("%: % instances in the frustum, % drawn, % by the second phase\n", label, all.drawn.count, drawn.drawn.count, drawn.second)

        for index in 1 until 3
        {
            let differing = differentPixels(images[0], images[index])
            Swag.require(differing == 0, Format.toString("%: % pixels differ from the CPU culling with renderer %", label, differing, index))
        }
    }

    Swag.require(fewer, "the wall hides no instance")
    Swag.require(uncovered, "the second phase draws no uncovered instance")
}

// Two-phase occlusion culling on the GPU draws the same image as the frustum test alone and as
// the CPU culling, in the forward path with and without multisampling and in the screen-space
// path, while it draws fewer of the instances a wall hides.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    compareOcclusion(device, false, 4)
    compareOcclusion(device, false, 1)
    compareOcclusion(device, true, 1)
}

// Returns the largest difference of one channel between two pixels of `a` and `b`.
func largestDifference(a, b: Pixel.Image)->s32
{
    var result = 0_s32
    for y in a.height
    {
        for x in a.width
        {
            let left  = a.pixelColor(x, y)
            let right = b.pixelColor(x, y)
            result = Math.max(result, Math.abs(cast(s32, left.r) - right.r))
            result = Math.max(result, Math.abs(cast(s32, left.g) - right.g))
            result = Math.max(result, Math.abs(cast(s32, left.b) - right.b))
        }
    }

    return result
}

// Renders the wall scene along the camera path of [[compareOcclusion]] through the visibility
// buffer, with the screen-space passes when `screenSpace` is set and the small triangles
// rasterized in compute when `software` is set: with the instances culled on the CPU, on the GPU
// against the frustum, and on the GPU in two phases, whose buckets the visibility passes draw. A
// few cubes that the CPU draws stand among them, rasterized in compute with `software`. Requires
// the image of the CPU culling through the buffer from the two others at every frame, and that
// image within the tolerance of the visibility buffer of the forward frame with two-phase
// culling.
func compareVisibilityOcclusion(gpu: Prism.IDevice, screenSpace, software: bool)
{
    var scene     = screenCube()
    var forward   = occlusionRenderer(gpu, ref scene, true, true, screenSpace, 1)
    var cpu       = occlusionRenderer(gpu, ref scene, false, false, screenSpace, 1)
    var frustum   = occlusionRenderer(gpu, ref scene, true, false, screenSpace, 1)
    var occluding = occlusionRenderer(gpu, ref scene, true, true, screenSpace, 1)
    let renderers: [4] *Prism.Renderer = [ref forward, ref cpu, ref frustum, ref occluding]
    for index in 1 until 4
    {
        renderers[index].settings.visibilityBuffer = true
        renderers[index].settings.softwareRaster   = software
    }

    let target = expect gpu.createTarget({width: 192, height: 128})
    defer gpu.destroyTarget(target)

    // The cubes the CPU draws: their instances have joints, which their mesh does not use.
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var hidden = addWallScene(ref world)
    for index in 4
    {
        discard world.addDeformed(0, Matrix4x4.createTranslation({cast(f32, index) * 4 - 6, 2.5, 5}), 1, 0)
    }

    var camera = Prism.OrbitCamera{target: {0, 0, 0}, distance: 22, pitch: Angle.fromDegrees(8), sceneRadius: 80}

    let yaws: [12] f32 = [0, 0, 0, 10, 20, 35, 50, 50, 50, 50, 5, 5]
    var fewer          = false
    var uncovered      = false
    for yaw, step in yaws
    {
        let label = Format.toString("visibility, screen space %, software %, step %", screenSpace, software, step)
        camera.yaw = Angle.fromDegrees(yaw)
        switch step
        {
        case 7:
            world.setTransform(hidden[0], Matrix4x4.createTranslation({-3, 3, 6}))
            world.setTransform(hidden[1], Matrix4x4.createTranslation({0, 0, -12}))
            for index in 20 until 40
            {
                world.remove(hidden[index])
            }

            for index in 10
            {
                discard world.add(0, Matrix4x4.createTranslation({cast(f32, index) * 2 - 9, 4.5, cast(f32, index) * -1.5}))
            }

        case 10:
            occluding.viewState.restart()

        default:
            break
        }

        var images: [4] Pixel.Image
        for index in 4
        {
            expect renderers[index].render(ref world, camera, target, {0.02, 0.02, 0.03, 1})
            images[index] = expect gpu.readTarget(target)
        }

        // The visibility passes take the place of the depth prepass in both phases.
        Swag.require(occluding.gpuCulling.occludes, label)
        Swag.require(occluding.recordedDraws.keys.count > 0, label)
        Swag.require(livePasses(ref occluding, "depth prepass") == 0, label)
        Swag.require(livePasses(ref occluding, "visibility") == 1, label)
        Swag.require(livePasses(ref occluding, "visibility, second phase") == (screenSpace ? 0 : 1), label)
        Swag.require(livePasses(ref occluding, "visibility merge") == (software ? 1 : 0), label)
        Swag.require(livePasses(ref occluding, "visibility raster, second phase") == (software and not screenSpace ? 1 : 0), label)
        Swag.require(livePasses(ref frustum, "instance culling") == 1, label)

        let all   = readCulled(gpu, ref frustum)
        let drawn = readCulled(gpu, ref occluding)
        for item in drawn.drawn
        {
            Swag.require(all.drawn.contains(item), Format.toString("%: instance % is drawn outside the frustum", label, item >> 32))
        }

        if step != 0 and step != 10
        {
            fewer = fewer or drawn.drawn.count < all.drawn.count
        }

        uncovered = uncovered or drawn.second > 0
        Console.printf("%: % instances in the frustum, % drawn, % by the second phase\n", label, all.drawn.count, drawn.drawn.count, drawn.second)

        // The culled buckets name the same surfaces as the CPU draws of the same buffer.
        for index in 2 until 4
        {
            let differing = differentPixels(images[1], images[index])
            Swag.require(differing == 0, Format.toString("%: % pixels differ from the CPU culling with renderer %", label, differing, index))
        }

        // The buffer itself stays within its tolerance of the forward frame.
        let forwardDiffering = differentPixels(images[0], images[1])
        let forwardLargest   = largestDifference(images[0], images[1])
        Console.printf("%: % pixels differ from the forward frame, by at most % codes\n", label, forwardDiffering, forwardLargest)
        Swag.require(forwardLargest <= 4 and forwardDiffering * 200 <= images[0].width * images[0].height, label)
    }

    Swag.require(fewer, "the wall hides no instance")
    Swag.require(uncovered, "the second phase draws no uncovered instance")
}

// Through the visibility buffer, two-phase occlusion culling on the GPU draws its buckets into
// the buffer, in the forward path, where the visibility passes take the role of the depth
// prepass, and in the screen-space path, and with the small triangles rasterized in compute, and
// the image is the one of the CPU culling through the buffer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    Swag.require(gpu.features().primitiveIds)
    compareVisibilityOcclusion(device, false, false)
    compareVisibilityOcclusion(device, true, false)
    if gpu.features().fragmentInt64Atomics
    {
        compareVisibilityOcclusion(device, false, true)
    }
}
