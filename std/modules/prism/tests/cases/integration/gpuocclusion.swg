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

func readCulled(gpu: Prism.IDevice, culling: *const GpuCulling)->OcclusionReadback
{
    let culled   = culling.captured()
    let size     = culling.buffers[culling.current].outputCapacity * 4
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

        if culling.occludes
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
func compareOcclusion(gpu: Prism.IDevice, screenSpace: bool, samples: u32, width = 192_u32, height = 128_u32)
{
    var scene     = screenCube()
    var cpu       = occlusionRenderer(gpu, ref scene, false, false, screenSpace, samples)
    var frustum   = occlusionRenderer(gpu, ref scene, true, false, screenSpace, samples)
    var occluding = occlusionRenderer(gpu, ref scene, true, true, screenSpace, samples)
    let renderers: [3] *Prism.Renderer = [ref cpu, ref frustum, ref occluding]
    let target    = expect gpu.createTarget({width: width, height: height})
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
            images[index] = expect Prism.readTarget(gpu, target)
        }

        Swag.require(occluding.gpuCulling.occludes, label)
        let all   = readCulled(gpu, ref frustum.gpuCulling)
        let drawn = readCulled(gpu, ref occluding.gpuCulling)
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
    compareOcclusion(device, true, 1, 193, 129)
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
            images[index] = expect Prism.readTarget(gpu, target)
        }

        // The visibility passes take the place of the depth prepass in both phases.
        Swag.require(occluding.gpuCulling.occludes, label)
        Swag.require(occluding.recordedDraws.keys.count > 0, label)
        Swag.require(livePasses(ref occluding, "depth prepass") == 0, label)
        let combined = requireVisibilityPath(ref occluding, screenSpace, true)
        Swag.require(livePasses(ref occluding, "visibility, second phase") == (screenSpace ? 0 : 1), label)
        Swag.require(livePasses(ref occluding, "visibility merge") == (software and not combined ? 1 : 0), label)
        if combined
        {
            Swag.require(livePasses(ref occluding, "g-buffer, second phase") == 1, label)
        }

        Swag.require(livePasses(ref occluding, "visibility raster, second phase") == (software and not screenSpace ? 1 : 0), label)
        Swag.require(livePasses(ref frustum, "instance culling") == 1, label)

        let all   = readCulled(gpu, ref frustum.gpuCulling)
        let drawn = readCulled(gpu, ref occluding.gpuCulling)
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

// Returns word `word` of the culled buffer of the last frame of `renderer`.
func culledWord(gpu: Prism.IDevice, renderer: *Prism.Renderer, word: u32)->u32
{
    let culled   = renderer.gpuCulling.captured()
    let readback = expect gpu.createBuffer(Prism.BufferDesc{size: 4, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    var commands: Prism.CommandList
    commands.barrier(Prism.Barrier.ofBuffer(culled.buffer, .AnyRead, .CopySource))
    commands.copyBuffer(culled.buffer, cast(u64, word) * 4, readback, 0, 4)
    commands.barrier(Prism.Barrier.ofBuffer(culled.buffer, .CopySource, .AnyRead))
    let lists: [1] *const Prism.CommandList = [ref commands]
    let ticket = expect gpu.submit(Prism.SubmitDesc{lists: lists})
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, 4)
    let bytes = expect gpu.mapBuffer(readback)
    return cast([*] const u32, bytes.buffer)[0]
}

// Renders a wall, rows of small cubes behind it and blocks of them behind the camera, added in a
// shuffled order so that the order of the slots follows no region of space, with the instances
// culled on the GPU with and without the hierarchy of boxes over the slots (std.prism.135),
// against the frustum alone or in two phases with `occlusion`. Requires the same draws and the
// same image at every frame, while instances move out of their region, in front of the wall and
// behind the camera, and fewer tests with the hierarchy, its nodes and slots together, than slots
// without it; prints the tests of each.
func compareTreeCulling(gpu: Prism.IDevice, occlusion: bool)
{
    var scene = screenCube()
    var plain = occlusionRenderer(gpu, ref scene, true, occlusion, false, 1)
    var tree  = occlusionRenderer(gpu, ref scene, true, occlusion, false, 1)
    plain.viewState.gpuCulling.treeCulling = false
    let renderers: [2] *Prism.Renderer = [ref plain, ref tree]
    let target = expect gpu.createTarget({width: 192, height: 128})
    defer gpu.destroyTarget(target)

    // Rows of cubes behind the wall, then blocks behind the camera, placed in a shuffled order.
    var places: Array!{Matrix4x4}
    for row in 16
    {
        for column in 64
        {
            let place = Vector3{cast(f32, column) * 0.18 - 5.7, cast(f32, row % 3) - 1, cast(f32, row) * -1.5 - 1}
            places.add(Matrix4x4.createScale({0.15, 0.15, 0.15}).multiplied(Matrix4x4.createTranslation(place)))
        }
    }

    for row in 16
    {
        for column in 64
        {
            let place = Vector3{cast(f32, column) * 0.5 - 16, cast(f32, row % 4) - 2, cast(f32, row) * 2 + 40}
            places.add(Matrix4x4.createScale({0.4, 0.4, 0.4}).multiplied(Matrix4x4.createTranslation(place)))
        }
    }

    var order: Array!{u64}
    for index in places.count
    {
        order.add(index)
    }

    var seed = 0x2545_F491_u64
    for index in 1 until order.count
    {
        seed = seed * #wrap 6364136223846793005 + #wrap 1442695040888963407
        let other = (seed >> 33) % (index + 1)
        let kept  = order[index]
        order[index] = order[other]
        order[other] = kept
    }

    var world: Prism.RenderWorld
    world.extract(ref scene)
    var handles: Array!{Prism.InstanceHandle}
    handles.resize(places.count)
    for index in order
    {
        handles[index] = world.add(0, places[index])
    }

    let hidden = handles.toSlice()[0 until 1024]
    let behind = handles.toSlice()[1024 until 2048]

    // The wall fills the view, so that the coarse levels of the pyramid hold its depth too.
    discard world.add(0, Matrix4x4.createScale({60, 40, 0.5}).multiplied(Matrix4x4.createTranslation({0, 0, 3})))
    let camera = Prism.OrbitCamera{target: {0, 0, 0}, distance: 22, pitch: Angle.fromDegrees(8), sceneRadius: 80}

    var plainTests = 0_u64
    var slotTests  = 0_u64
    var nodeTests  = 0_u64
    var drawn      = 0_u64
    var frames     = 0_u64
    for step in 4
    {
        switch step
        {
        // A row behind the camera moves in front of the wall, which grows the boxes of the nodes
        // above them and brings its instances into view.
        case 1:
            for column in 64
            {
                world.setTransform(behind[column], Matrix4x4.createScale({0.3, 0.3, 0.3}).multiplied(Matrix4x4.createTranslation({cast(f32, column) * 0.2 - 6.3, -2.5, 6})))
            }

        // One cube behind the wall comes out in front of it, one of the moved row goes back
        // behind the camera, and the rest of the moved row leaves.
        case 2:
            world.setTransform(hidden[200], Matrix4x4.createTranslation({2, 2.5, 6}))
            world.setTransform(behind[3], Matrix4x4.createTranslation({0, 0, 50}))
            for column in 10 until 64
            {
                world.remove(behind[column])
            }

        // A cube behind the wall goes behind the camera, and another comes out in front of it.
        case 3:
            world.setTransform(hidden[300], Matrix4x4.createTranslation({0, 0, 60}))
            world.setTransform(hidden[301], Matrix4x4.createTranslation({-2, 2.5, 6}))

        default:
            break
        }

        for frame in 3
        {
            let label = Format.toString("occlusion %, step %, frame %", occlusion, step, frame)
            var images: [2] Pixel.Image
            var slots:  [2] u32
            var nodes:  [2] u32
            var draws:  [2] Array!{u64}
            for index in 2
            {
                expect renderers[index].render(ref world, camera, target, {0.02, 0.02, 0.03, 1})
                images[index] = expect Prism.readTarget(gpu, target)
                Swag.require(renderers[index].gpuCulling.occludes == occlusion, label)
                let scratch = renderers[index].gpuCulling.pass.constants.scratch
                slots[index] = culledWord(gpu, renderers[index], scratch)
                nodes[index] = culledWord(gpu, renderers[index], scratch + 1)
                draws[index] = readCulled(gpu, ref renderers[index].gpuCulling).drawn
            }

            Swag.require(draws[0].count == draws[1].count, Format.toString("%: % draws without the tree, % with", label, draws[0].count, draws[1].count))
            for item, index in draws[0]
            {
                Swag.require(item == draws[1][index], Format.toString("%: draw % of instance % differs", label, index, item >> 32))
            }

            let differing = differentPixels(images[0], images[1])
            Swag.require(differing == 0, Format.toString("%: % pixels differ", label, differing))
            Swag.require(nodes[0] == 0 and slots[1] + nodes[1] < slots[0], Format.toString("%: % slot tests without the tree, % slots and % nodes with", label, slots[0], slots[1], nodes[1]))
            plainTests += slots[0]
            slotTests  += slots[1]
            nodeTests  += nodes[1]
            drawn      += draws[0].count
            frames     += 1
        }
    }

    Console.printf("tree culling, occlusion %: % slots in shuffled order, % frames, % slot tests without the tree, % slot and % node tests with, % draws, identical pixels\n",
                   occlusion,
                   world.slotCount(),
                   frames,
                   plainTests,
                   slotTests,
                   nodeTests,
                   drawn)
}

// Testing the hierarchy of boxes over the slots before the slots draws the same instances and the
// same image as testing every slot, against the frustum alone and in two phases, while instances
// move in and out of view and from behind the wall, and tests fewer boxes, whatever the order of
// the slots.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    compareTreeCulling(device, false)
    compareTreeCulling(device, true)
}

// Two compact groups straddle an empty view. Swapping their first leaves leaves the
// slots and their leaf sizes unchanged but stretches both branches across the view.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        reportSkippedCase()
        return
    }

    var scene = screenCube()
    scene.roots.clear()
    var renderer = occlusionRenderer(gpu, ref scene, true, false, false, 1)
    var world: RenderWorld
    world.extract(ref scene)

    const Leaf = InstanceTree.Fanout
    const Branch = Leaf * Leaf
    func place(slot: u64, swapped: bool)->Matrix4x4
    {
        let left = (slot < Branch) != swapped
        let x    = cast(f32, (slot / Leaf) % Leaf) * 0.125
        let y    = cast(f32, (slot / 8) % 8) * 0.0125 - 0.04375
        let z    = cast(f32, slot % 8) * 0.0125 - 0.04375
        return Matrix4x4.createScale({0.1, 0.1, 0.1}).multiplied(Matrix4x4.createTranslation({x + (left ? -500 : 500), y, z}))
    }

    var handles: Array!{InstanceHandle}
    handles.reserve(2 * Branch)
    for slot in 2 * Branch
    {
        handles.add(world.add(0, place(slot, false)))
    }

    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{distance: 6, sceneRadius: 1024, pitch: Angle.fromDegrees(15)}
    let clear  = Vector4{0, 0, 0, 1}
    expect renderer.render(ref world, camera, target, clear)
    let empty = expect Prism.readTarget(gpu, target)
    let first = culledWord(gpu, ref renderer, renderer.gpuCulling.pass.constants.scratch + 1)
    Swag.require(first > 0)
    let generation = renderer.drawTable().tree.generation

    for offset in Leaf
    {
        world.setTransform(handles[offset], place(offset, true))
        world.setTransform(handles[Branch + offset], place(Branch + offset, true))
    }

    expect renderer.render(ref world, camera, target, clear)
    let swapped = expect Prism.readTarget(gpu, target)
    let scratch = renderer.gpuCulling.pass.constants.scratch
    let nodes   = culledWord(gpu, ref renderer, scratch + 1)
    let slots   = culledWord(gpu, ref renderer, scratch)
    Console.printf("instance leaf swap: % nodes before, % nodes and % slots after\n", first, nodes, slots)
    Swag.require(renderer.drawTable().tree.generation == generation + 1 and nodes == first and slots == 0, "the middle view still traverses the old branches")
    Swag.require(swapped.pixels.toSlice() == empty.pixels.toSlice())

    var left = camera
    left.target.x = -496
    expect renderer.render(ref world, left, target, clear)
    let clustered = expect Prism.readTarget(gpu, target)
    let drawn     = readCulled(gpu, ref renderer.gpuCulling).drawn
    renderer.viewState.gpuCulling.treeCulling = false
    expect renderer.render(ref world, left, target, clear)
    let flat = expect Prism.readTarget(gpu, target)
    Swag.require(drawn.count > 0 and drawn.toSlice() == readCulled(gpu, ref renderer.gpuCulling).drawn.toSlice())
    Swag.require(clustered.pixels.toSlice() == flat.pixels.toSlice())
}

// A thin triangle at a large offset straddles the rounded world-space bounds edge.
#[Swag.TestTag("integration.renderer.vulkan.classicprecision")]
#test
{
    const Far = 1048576_f32
    let vertices: [3] Vector3 = [{3.0 / 64, -1.0 / 64, -1}, {5.0 / 64, 0, -1}, {3.0 / 64, 1.0 / 64, -1}]
    var scene = screenCube()
    scene.materials[0] = {baseColor: {1, 0, 0, 1}, unlit: true, doubleSided: true}
    scene.materials.add(Material{baseColor: {0, 0, 1, 1}, unlit: true, doubleSided: true})
    let triangle = ref scene.meshes[0].primitives[0]
    triangle.material = 0
    triangle.positions.clear()
    triangle.positions.add(vertices)
    triangle.indices.clear()
    triangle.indices.add([0_u32, 1, 2])
    var wall: Primitive
    wall.positions.add([{ -1, -0.5, -0.75}, {0, -0.5, -0.75}, {-1, 0.5, -0.75}, {0, 0.5, -0.75}])
    wall.indices.add([0_u32, 1, 2, 2, 1, 3])
    wall.material = 1
    var mesh: Mesh
    mesh.primitives.add(#move wall)
    scene.meshes.add(#move mesh)

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let desc = TargetDesc{width: 128, height: 128}
    let target = expect gpu.createTarget(desc)
    defer gpu.destroyTarget(target)
    var frustum = occlusionRenderer(gpu, ref scene, true, false, false, 1)
    var occluding = occlusionRenderer(gpu, ref scene, true, true, false, 1)
    frustum.settings.solarSky.enabled = false
    occluding.settings.solarSky.enabled = false
    frustum.settings.toneMapper = .Clamp
    occluding.settings.toneMapper = .Clamp
    let frustumView = frustum.createView()
    let occlusionView = occluding.createView()
    defer frustum.destroyView(frustumView)
    defer occluding.destroyView(occlusionView)
    let culling = ref (unwrap occluding.stateOf(occlusionView)).gpuCulling
    var world: RenderWorld
    world.extract(ref scene)
    let probe = world.instancesOf(0)[0]
    let blocker = world.add(1, Matrix4x4.createIdentity())
    var projection = Matrix4x4.createPerspective(0.9, 1, 0.125, 3)
    projection.m[0, 0] = 2
    projection.m[1, 1] = 2
    let clear = Vector4{0, 0, 0, 1}

    for shift in [0.0_f32, Far, -Far]
    {
        let side = shift < 0 ? -1.0_f32 : 1.0_f32
        let eye = shift - side * 0.125
        let camera = RenderCamera{view: Matrix4x4.createTranslation({-eye, 0, 0}), projection: projection}
        var placement = Matrix4x4.createTranslation({shift, 0, 0})
        placement.m[0, 0] = side
        placement.m[1, 0] = shift > 0 ? 0.25 : 0
        world.setTransform(probe, placement)
        var cover = Matrix4x4.createTranslation({shift + side * 0.5, 0, 0})
        cover.m[0, 0] = side
        world.setTransform(blocker, cover)
        expect occluding.resetView(occlusionView)
        let request = RenderView{view: occlusionView, explicitCamera: ref camera, target: target, settings: occluding.settings, background: clear}
        let id = DrawItem{instance: probe.slot, primitive: 0}.id()
        for _ in 4
        {
            expect occluding.renderViews(ref world, [request])
        }
        Swag.require(culling.instanceSecond)
        let hidden = readCulled(gpu, culling)
        Swag.require(not hidden.drawn.contains(id))

        cover.m[3, 0] = shift
        world.setTransform(blocker, cover)
        expect frustum.renderViews(ref world, [RenderView{view: frustumView, explicitCamera: ref camera, target: target, settings: frustum.settings, background: clear}])
        let reference = expect Prism.readTarget(gpu, target)
        var probePixels = 0_u32
        for y in reference.height
        {
            for x in reference.width
            {
                let texel = reference.pixelColor(x, y)
                probePixels += texel.r > texel.b ? 1 : 0
            }
        }
        Swag.require(probePixels > 0)
        expect occluding.renderViews(ref world, [request])
        let recovered = readCulled(gpu, culling)
        let actual = expect Prism.readTarget(gpu, target)
        let differences = differentPixels(reference, actual)
        Console.printf("classic precision: offset %, second-phase draws %, probe pixels %, pixels different %\n", shift, recovered.second, probePixels, differences)
        Swag.require(recovered.drawn.contains(id) and recovered.second and not differences)
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
