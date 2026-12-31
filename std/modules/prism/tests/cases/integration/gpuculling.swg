#global private

using Core, Core.Math

// Returns a scene of three meshes: a cube, a mesh of a cube and a half-size cube three units away
// as two primitives of their own material, and a flat slab.
func cullingScene()->Prism.Scene
{
    var result = screenCube()
    result.nodes.clear()
    result.roots.clear()
    result.materials[0].baseColor = {0.9, 0.5, 0.2, 1}
    result.materials.add(Prism.Material{baseColor: {0.2, 0.6, 0.9, 1}})
    result.materials.add(Prism.Material{baseColor: {0.3, 0.9, 0.3, 1}})

    var pair: Prism.Mesh
    for side in 2
    {
        var primitive = result.meshes[0].primitives[0]
        for ref position in primitive.positions where side == 1
        {
            deref position = deref position * 0.5 + Vector3{3, 0, 0}
        }

        primitive.material = cast(u32, side + 1)
        pair.primitives.add(#move primitive)
    }

    result.meshes.add(#move pair)
    var slab = result.meshes[0].primitives[0]
    for ref position in slab.positions
    {
        position.x *= 8
        position.z *= 8
        position.y *= 0.25
    }

    slab.material = 2
    var mesh: Prism.Mesh
    mesh.primitives.add(#move slab)
    result.meshes.add(#move mesh)
    return result
}

// Adds a block of cubes in three layers, the layers behind the front rows hidden by them, some
// two-cube meshes among them, some mirrored, and instances far outside the view.
func addCrowd(world: *Prism.RenderWorld)->Array!{Prism.InstanceHandle}
{
    var result: #returntype
    for layer in 3
    {
        for row in 24
        {
            for column in 24
            {
                let index = (layer * 24 + row) * 24 + column
                let place = Vector3{cast(f32, column) * 2 - 23, cast(f32, layer) * 1.5, cast(f32, row) * -2 + 10}
                var model = Matrix4x4.createTranslation(place)
                if index % 7 == 3
                {
                    model = Matrix4x4.createScale({-1, 1, 1}).multiplied(model)
                }

                result.add(world.add(index % 5 == 0 ? 1 : 0, model))
            }
        }
    }

    for index in 64
    {
        let angle = cast(f32, index) * 0.0982
        result.add(world.add(index % 2, Matrix4x4.createTranslation({Math.cos(angle) * 300, 0, Math.sin(angle) * 300})))
    }

    discard world.add(2, Matrix4x4.createTranslation({0, -1, 0}))
    return result
}

// Returns the draws `renderer` culled on the GPU in its last frame, read back from its culled
// buffer: one identifier per instance and primitive ([[Prism.DrawItem.id]]), in increasing order.
internal func gpuCulled(gpu: Prism.IDevice, renderer: *Prism.Renderer)->Array!{u64}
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
        let count = words[bucket.arguments + 1]
        for index in count
        {
            result.add(Prism.DrawItem{instance: words[bucket.position + index], primitive: bucket.primitive}.id())
        }
    }

    result.sort()
    return result
}

// Returns the draws `renderer` culled on the CPU in its last frame, in increasing order.
func cpuCulled(renderer: *const Prism.Renderer)->Array!{u64}
{
    var result: #returntype
    for item in renderer.recordedDraws.items
    {
        result.add(item.id())
    }

    result.sort()
    return result
}

// Returns a renderer of `scene` without shadows, with the screen-space passes when `screenSpace`
// is set, culling its instances on the GPU against the frustum alone when `gpuCulling` is set,
// and drawing its opaque surfaces through the visibility buffer when `visibility` is set.
func cullingRenderer(gpu: Prism.IDevice, scene: *Prism.Scene, screenSpace, gpuCulling: bool, visibility = false)->Prism.Renderer
{
    var result = expect Prism.Renderer.create(gpu, {quality: .Reference})
    result.settings.screenSpace.enabled  = screenSpace
    result.settings.shadows.enabled      = false
    result.settings.exposure             = {0.5}
    result.settings.environmentIntensity = 0
    result.settings.gpuCulling           = gpuCulling
    result.settings.gpuOcclusion         = false
    result.settings.samples              = visibility ? 1 : result.settings.samples
    result.settings.visibilityBuffer     = visibility
    expect result.upload(scene)
    return result
}

// Returns how many pixels of `a` and `b` differ.
internal func differingPixels(a, b: Pixel.Image)->u32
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

// Renders the crowd with and without GPU culling, the screen-space passes on when `screenSpace` is
// set, through the visibility buffer when `visibility` is set, before and after the world changes,
// and requires the same draws and the same image.
func compareCulling(gpu: Prism.IDevice, screenSpace: bool, visibility = false)
{
    var scene       = cullingScene()
    var cpuRenderer = cullingRenderer(gpu, ref scene, screenSpace, false, visibility)
    var gpuRenderer = cullingRenderer(gpu, ref scene, screenSpace, true, visibility)
    let renderers: [2] *Prism.Renderer = [ref cpuRenderer, ref gpuRenderer]
    let target      = expect gpu.createTarget({width: 256, height: 192})
    defer gpu.destroyTarget(target)

    var world: Prism.RenderWorld
    world.extract(ref scene)
    var crowd  = addCrowd(ref world)
    let camera = Prism.OrbitCamera{target: {0, 0, 0}, distance: 24, yaw: Angle.fromDegrees(30), pitch: Angle.fromDegrees(20), sceneRadius: 80}

    for step in 3
    {
        if step == 1
        {
            // Moves that make mirrored instances plain, removals, and additions, some mirrored.
            for index in 0 until crowd.count where index % 11 == 0
            {
                let moved = index / 11
                world.setTransform(crowd[index], Matrix4x4.createTranslation({cast(f32, moved % 12) * 2.5 - 14, cast(f32, moved / 12) * 2.5 + 3, -4}))
            }

            for index in 0 until crowd.count where index % 17 == 0
            {
                world.remove(crowd[index])
            }

            for index in 40
            {
                discard world.add(index % 2, Matrix4x4.createScale({index % 3 == 0 ? -1 : 1, 1, 1}).multiplied(Matrix4x4.createTranslation({cast(f32, index) * 5 - 100, 5, 4})))
            }
        }
        else if step == 2
        {
            // The whole crowd leaves, but for a few instances.
            for index in 0 until crowd.count where index % 17 != 0 and index % 97 != 0
            {
                world.remove(crowd[index])
            }
        }

        var images: [2] Pixel.Image
        for index in 2
        {
            expect renderers[index].render(ref world, camera, target, {0.02, 0.02, 0.03, 1})
            images[index] = expect Prism.readTarget(gpu, target)
        }

        let gpuItems = gpuCulled(gpu, ref gpuRenderer)
        let cpuItems = cpuCulled(ref cpuRenderer)
        Swag.require(gpuRenderer.recordedDraws.keys.count == 0)
        Swag.require(gpuRenderer.gpuCulling.buckets.count == 7, Format.toString("screen space %, step %: % buckets", screenSpace, step, gpuRenderer.gpuCulling.buckets.count))
        Swag.require(cpuItems.count > 0 and cpuItems.count < world.instanceCount())
        Swag.require(gpuItems.count == cpuItems.count, Format.toString("screen space %, step %: % draws on the GPU, % on the CPU", screenSpace, step, gpuItems.count, cpuItems.count))
        for item, index in gpuItems
        {
            Swag.require(item == cpuItems[index], Format.toString("screen space %, step %: draw % of instance % differs", screenSpace, step, index, cpuItems[index] >> 32))
        }

        // Through the visibility buffer, the buckets are drawn into it and resolved there.
        if visibility
        {
            discard requireVisibilityPath(ref gpuRenderer, screenSpace, true)
            Swag.require(livePasses(ref gpuRenderer, "depth prepass") == 0)
            for bucket in gpuRenderer.gpuCulling.buckets
            {
                Swag.require(bucket.resolve != Prism.PipelineCache.Missing)
            }
        }

        let differing = differingPixels(images[0], images[1])
        Swag.require(differing == 0, Format.toString("screen space %, visibility %, step %: % pixels differ", screenSpace, visibility, step, differing))
    }
}

// Culling instances on the GPU draws the same image as culling them on the CPU, from a crowd of
// instances partly outside the view and partly hidden, before and after the world changes, in
// the forward path and in the screen-space path, whose G-buffer reads the previous transforms.
// The GPU keeps exactly the draws the CPU keeps, read back from its culled buffer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    compareCulling(device, false)
    compareCulling(device, true)
}

// An arriving slot is drawn alongside slots from the old hierarchy. Moving a slot of the old
// tree into view invalidates that prefix, and every visible slot survives the replacement.
func compareGrowingTree(gpu: Prism.IDevice, occlusion: bool)
{
    var scene    = cullingScene()
    var renderer = cullingRenderer(gpu, ref scene, false, true)
    renderer.settings.gpuOcclusion = occlusion
    renderer.settings.samples = 1
    let target   = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    let camera   = Prism.OrbitCamera{distance: 8, sceneRadius: 30}
    let clear    = Vector4{0.02, 0.02, 0.03, 1}

    var world: Prism.RenderWorld
    world.extract(ref scene)
    let offscreen = Matrix4x4.createTranslation({5000, 0, 0})
    let established = world.add(0, Matrix4x4.createTranslation({1.5, 0, 0}))
    let moved = world.add(0, offscreen)
    for _ in Prism.DrawTable.BackgroundTreeSlots
    {
        discard world.add(0, offscreen)
    }

    expect renderer.render(ref world, camera, target, clear)
    (unwrap renderer.drawTable().treeBuild).work.wait()
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(renderer.drawTable().hasHierarchy())
    let previous = gpuCulled(gpu, ref renderer)
    let oldDraw  = Prism.DrawItem{instance: established.slot, primitive: 0}.id()
    Swag.require(previous.count == 1 and previous[0] == oldDraw)

    let prefix   = world.slotCount()
    let arrival  = world.add(0, Matrix4x4.createIdentity())
    let newDraw  = Prism.DrawItem{instance: arrival.slot, primitive: 0}.id()
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(renderer.drawTable().hasHierarchy() and renderer.gpuCulling.pass.firstFlat == prefix)
    Swag.require(renderer.gpuCulling.instanceSecond == occlusion)
    if occlusion
    {
        Swag.require(renderer.gpuCulling.secondPass.firstFlat == prefix)
    }

    let partial = gpuCulled(gpu, ref renderer)
    Swag.require(partial.count == 2 and partial[0] == oldDraw and partial[1] == newDraw)

    // Grow the slot history past its old boundary while the tree still covers the same prefix.
    (unwrap renderer.drawTable().treeBuild).work.wait()
    for _ in Prism.DrawTable.DenseCullChanges
    {
        discard world.add(0, offscreen)
    }

    expect renderer.render(ref world, camera, target, clear)
    Swag.require(renderer.drawTable().hasHierarchy() and renderer.gpuCulling.pass.firstFlat == prefix)
    Swag.require(renderer.gpuCulling.pass.constants.history & Prism.Shading.CullHistoryValid == 0)
    let grown = gpuCulled(gpu, ref renderer)
    Swag.require(Slice.equals(grown.toSlice(), partial.toSlice()))

    // Once a slot of the old tree moves into view it needs the complete flat pass.
    world.setTransform(moved, Matrix4x4.createTranslation({-1.5, 0, 0}))
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(not renderer.drawTable().hasHierarchy())
    let movedDraw = Prism.DrawItem{instance: moved.slot, primitive: 0}.id()
    let flat = gpuCulled(gpu, ref renderer)
    Swag.require(flat.count == 3 and flat[0] == oldDraw and flat[1] == movedDraw and flat[2] == newDraw)

    (unwrap renderer.drawTable().treeBuild).work.wait()
    expect renderer.render(ref world, camera, target, clear)
    Swag.require(renderer.drawTable().hasHierarchy() and renderer.drawTable().firstFlatSlot() == world.slotCount())
    let hierarchical = gpuCulled(gpu, ref renderer)
    Swag.require(Slice.equals(hierarchical.toSlice(), flat.toSlice()))
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    compareGrowingTree(device, false)
    compareGrowingTree(device, true)
}

// Growing the device tables preserves the unchanged prefix and uploads a changed old
// slot and the new slots before a later GPU submission reads them.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var table: Prism.DrawTable
    defer table.release(gpu)
    var scene = cullingScene()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let original = Matrix4x4.createTranslation({5000, 0, 0})
    for _ in 34000
    {
        discard world.add(0, original)
    }

    let moved = world.add(0, original)
    for _ in 1999
    {
        discard world.add(0, original)
    }

    expect table.upload(gpu, ref world, true)
    let drawBuffer = table.buffer.buffer
    let cullBuffer = table.cullBuffer.buffer
    world.setTransform(moved, Matrix4x4.createTranslation({1, 2, 3}))
    for _ in 10000
    {
        discard world.add(1, Matrix4x4.createTranslation({0, 10, 0}))
    }

    expect table.upload(gpu, ref world, true)
    Swag.require(table.buffer.buffer != drawBuffer and table.cullBuffer.buffer != cullBuffer)
    const DrawBytes = #sizeof(Prism.Shading.DrawConstants)
    const CullBytes = #sizeof(Prism.CullRecord)
    for slot in [0_u32, moved.slot, cast(u32, world.slotCount() - 1)]
    {
        let draw = readFloats(gpu, table.buffer.buffer, cast(u64, slot) * DrawBytes, DrawBytes / #sizeof(f32))
        let cull = readFloats(gpu, table.cullBuffer.buffer, cast(u64, slot) * CullBytes, CullBytes / #sizeof(f32))
        Swag.require(Memory.compare(draw.storage(), ref table.records[slot], DrawBytes) == 0)
        Swag.require(Memory.compare(cull.storage(), ref table.cullRecords[slot], CullBytes) == 0)
    }
}

// Vulkan copies the old primitive bounds and mesh offsets when a catalog append outgrows
// either GPU buffer. Read back the prefix and every appended row after several such mounts.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var table: Prism.DrawTable
    defer table.release(gpu)
    let scene = screenCube()
    var world: Prism.RenderWorld
    world.extract(ref scene)
    expect table.upload(gpu, ref world, true)
    let oldBoxes = table.primitiveBoxes.buffer
    let oldMeshes = table.meshPrimitives.buffer
    let draws = table.buffer.buffer
    let culls = table.cullBuffer.buffer

    var region = scene
    for _ in 12
    {
        for ref position in region.meshes[0].primitives[0].positions
        {
            position.y *= 1.25
        }

        world.appendMeshCatalog(ref region)
        expect table.upload(gpu, ref world, true)
    }

    Swag.require(table.primitiveBoxes.buffer != oldBoxes and table.meshPrimitives.buffer != oldMeshes)
    Swag.require(table.buffer.buffer == draws and table.cullBuffer.buffer == culls)
    let boxes = readFloats(gpu, table.primitiveBoxes.buffer, 0, world.primitiveBoxes.count * 8)
    for box, index in world.primitiveBoxes
    {
        let expected: [8] f32 = [box.center.x, box.center.y, box.center.z, 0, box.extent.x, box.extent.y, box.extent.z, 0]
        Swag.require(boxes.toSlice()[index * 8 until index * 8 + 8] == expected)
    }

    let words = readFloats(gpu, table.meshPrimitives.buffer, 0, (world.meshFirst.count + 3) & ~3_u64)
    Swag.require(Memory.compare(words.storage(), world.meshFirst.storage(), world.meshFirst.count * #sizeof(u32)) == 0)
    for i in world.meshFirst.count until words.count
    {
        Swag.require(words[i] == 0)
    }
}

// Returns the casters of each shadow view `renderer` drew in its last frame, one identifier per
// instance and primitive ([[Prism.DrawItem.id]]), in increasing order: those it culled on the CPU
// and, read back from its culled shadow buffer, those it culled on the GPU.
func shadowCasters(gpu: Prism.IDevice, renderer: *Prism.Renderer)->Array!{Array!{u64}}
{
    var result: #returntype
    let shadows = ref renderer.shadows
    for index in shadows.viewCount
    {
        var casters: Array!{u64}
        for item in shadows.views[index].items
        {
            casters.add(item.id())
        }

        result.add(#move casters)
    }

    let culling = ref renderer.viewState.shadowCulling
    if not culling.buckets.isEmpty()
    {
        let output   = culling.buffers[culling.current].output
        let size     = culling.buffers[culling.current].outputCapacity * 4
        let readback = expect gpu.createBuffer(Prism.BufferDesc{size: size, usage: .CopyDest, memory: .Readback}, [])
        defer gpu.destroyBuffer(readback)

        var commands: Prism.CommandList
        commands.barrier(Prism.Barrier.ofBuffer(output, .AnyRead, .CopySource))
        commands.copyBuffer(output, 0, readback, 0, size)
        commands.barrier(Prism.Barrier.ofBuffer(output, .CopySource, .AnyRead))
        let lists: [1] *const Prism.CommandList = [ref commands]
        let ticket = expect gpu.submit(Prism.SubmitDesc{lists: lists})
        expect gpu.wait(ticket)
        expect gpu.invalidateBuffer(readback, 0, size)
        let bytes = expect gpu.mapBuffer(readback)
        let words = cast([*] const u32, bytes.buffer)
        for index in shadows.viewCount
        {
            let draws = culling.drawsOf(index)
            for bucket in draws.buckets
            {
                let count = words[draws.arguments + bucket.index * 5 + 1]
                for entry in count
                {
                    result[index].add(Prism.DrawItem{instance: words[draws.position + bucket.offset + entry], primitive: bucket.primitive}.id())
                }
            }
        }
    }

    for ref casters in result
    {
        casters.sort()
    }

    return result
}

// Renders the crowd under a sun of four cascades, a spot light and a point light, with the shadow
// casters culled on the CPU and on the GPU, before and after the world changes, and requires the
// same casters in every shadow view and the same image. The GPU leaves the moved instances to the
// CPU.
func compareShadowCulling(gpu: Prism.IDevice, screenSpace: bool)
{
    func shadowRenderer(gpu: Prism.IDevice, scene: *Prism.Scene, screenSpace, gpuCulling: bool)->Prism.Renderer
    {
        var result = cullingRenderer(gpu, scene, screenSpace, gpuCulling)
        result.settings.shadows.enabled = true
        return result
    }

    var scene       = cullingScene()
    var cpuRenderer = shadowRenderer(gpu, ref scene, screenSpace, false)
    var gpuRenderer = shadowRenderer(gpu, ref scene, screenSpace, true)
    let renderers: [2] *Prism.Renderer = [ref cpuRenderer, ref gpuRenderer]
    let target      = expect gpu.createTarget({width: 256, height: 192})
    defer gpu.destroyTarget(target)

    var world: Prism.RenderWorld
    world.extract(ref scene)
    var crowd = addCrowd(ref world)
    let sun   = Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0.5}, {0, 1, 0}).inverted()
    discard world.addLight(Prism.Light{kind: .Directional, intensity: 3}, sun)
    discard world.addLight(Prism.Light{kind: .Spot, intensity: 400, range: 30}, Matrix4x4.createLookAt({-6, 9, 6}, {-2, 0, 0}, {0, 1, 0}).inverted())
    discard world.addLight(Prism.Light{kind: .Point, intensity: 200, range: 12}, Matrix4x4.createTranslation({6, 4, 2}))
    let camera = Prism.OrbitCamera{target: {0, 0, 0}, distance: 24, yaw: Angle.fromDegrees(30), pitch: Angle.fromDegrees(20), sceneRadius: 80}

    for step in 3
    {
        if step == 1
        {
            // Moves that make mirrored instances plain, removals, and additions, some mirrored.
            for index in 0 until crowd.count where index % 11 == 0
            {
                let moved = index / 11
                world.setTransform(crowd[index], Matrix4x4.createTranslation({cast(f32, moved % 12) * 2.5 - 14, cast(f32, moved / 12) * 2.5 + 3, -4}))
            }

            for index in 0 until crowd.count where index % 17 == 0
            {
                world.remove(crowd[index])
            }

            for index in 40
            {
                discard world.add(index % 2, Matrix4x4.createScale({index % 3 == 0 ? -1 : 1, 1, 1}).multiplied(Matrix4x4.createTranslation({cast(f32, index) * 5 - 100, 5, 4})))
            }
        }
        else if step == 2
        {
            for index in 0 until crowd.count where index % 17 != 0 and index % 97 != 0
            {
                world.remove(crowd[index])
            }
        }

        var images: [2] Pixel.Image
        for index in 2
        {
            expect renderers[index].render(ref world, camera, target, {0.02, 0.02, 0.03, 1})
            images[index] = expect Prism.readTarget(gpu, target)
        }

        // The GPU renderer culls every caster on the GPU, in one pass for every view.
        let views = cpuRenderer.shadows.viewCount
        Swag.require(views >= 6 and gpuRenderer.shadows.viewCount == views, Format.toString("step %: % and % shadow views", step, views, gpuRenderer.shadows.viewCount))
        Swag.require(livePasses(ref gpuRenderer, "shadow culling") == 1)
        Swag.require(gpuRenderer.viewState.shadowCulling.pass.constants.viewCount == views)

        let cpuCasters = shadowCasters(gpu, ref cpuRenderer)
        let gpuCasters = shadowCasters(gpu, ref gpuRenderer)
        var total      = 0_u64
        for index in views
        {
            // A moved instance is culled on the CPU, apart from the still casters.
            for item in gpuRenderer.shadows.views[index].items
            {
                Swag.require(world.isMoving(item.instance), Format.toString("step %, view %: a still instance culled on the CPU", step, index))
            }

            let expected = ref cpuCasters[index]
            let culled   = ref gpuCasters[index]
            Swag.require(culled.count == expected.count, Format.toString("screen space %, step %, view %: % casters on the GPU, % on the CPU", screenSpace, step, index, culled.count, expected.count))
            for item, position in culled
            {
                Swag.require(item == expected[position], Format.toString("screen space %, step %, view %: caster % differs", screenSpace, step, index, position))
            }

            total += expected.count
        }

        Swag.require(total > 0)
        let differing = differingPixels(images[0], images[1])
        Swag.require(differing == 0, Format.toString("screen space %, step %: % pixels differ", screenSpace, step, differing))
    }
}

// Culling the shadow casters on the GPU keeps, in every cascade and every view of a spot or point
// light, exactly the casters the CPU keeps, read back from the culled shadow buffer, and draws the
// same image, in the forward and the screen-space paths, before and after the world changes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    compareShadowCulling(device, false)
    compareShadowCulling(device, true)
}

// Through the visibility buffer, in the forward and screen-space paths, the instances culled on
// the GPU are drawn into the buffer and resolved there, and the image is the one of the CPU
// culling through the same buffer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    Swag.require(gpu.features().primitiveIds)
    compareCulling(device, false, true)
    compareCulling(device, true, true)
}

// A level of the tree can keep more nodes, over every shadow view, than a dispatch takes groups in
// one dimension: its workgroups are then folded into rows, and every view keeps all its casters.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var scene:     Prism.Scene
    var primitive: Prism.Primitive
    let corners:   [3] Vector3 = [{0, 0, 0}, {0.01, 0, 0}, {0, 0, 0.01}]
    let indices:   [3] u32     = [0, 1, 2]
    primitive.positions.add(corners)
    primitive.indices.add(indices)
    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)

    var renderer = cullingRenderer(gpu, ref scene, false, true)
    renderer.settings.solarSky.enabled     = false
    renderer.settings.shadows.enabled      = true
    renderer.settings.shadows.softShadows  = false
    renderer.settings.shadows.localMaxSize = 128
    const Side  = 300_u32
    const Views = 48_u32
    var world: Prism.RenderWorld
    world.extract(ref scene)
    for index in Side * Side
    {
        discard world.add(0, Matrix4x4.createTranslation({cast(f32, index % Side) * 0.01 - 1.5, 0, cast(f32, index / Side) * 0.01 - 1.5}))
    }

    for index in Views
    {
        let eye = Vector3{0.01 * cast(f32, index), 6, 0.01}
        discard world.addLight(Prism.Light{kind: .Spot, intensity: 10, range: 30}, Matrix4x4.createLookAt(eye, {}, {0, 0, 1}).inverted())
    }

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    let camera = Prism.OrbitCamera{distance: 8, pitch: Angle.fromDegrees(60), sceneRadius: 8}
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.viewState.shadowCulling.pass.levels == 0)

    // The first frame starts the tree build and scans the current slots. Check folding once
    // the next frame publishes the tree.
    (unwrap renderer.drawTable().treeBuild).work.wait()
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.drawTable().hasHierarchy())

    let culling = ref renderer.viewState.shadowCulling
    Swag.require(renderer.shadows.viewCount == Views and culling.pass.constants.viewCount == Views)
    let source   = ref culling.buffers[culling.current]
    let size     = source.outputCapacity * 4
    let readback = expect gpu.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var commands: Prism.CommandList
    commands.barrier(Prism.Barrier.ofBuffer(source.output, .AnyRead, .CopySource))
    commands.copyBuffer(source.output, 0, readback, 0, size)
    commands.barrier(Prism.Barrier.ofBuffer(source.output, .CopySource, .AnyRead))
    let lists: [1] *const Prism.CommandList = [ref commands]
    let ticket = expect gpu.submit(Prism.SubmitDesc{lists: lists})
    expect gpu.wait(ticket)
    expect gpu.invalidateBuffer(readback, 0, size)
    let words = cast([*] const u32, (expect gpu.mapBuffer(readback)).buffer)

    var folded = false
    for level in culling.pass.levels - 1
    {
        let arguments = words + culling.pass.constants.scratch + 2 + level * 4
        Swag.require(arguments[0] <= 65535 and arguments[1] <= 65535, "a level of the tree takes more groups than a dispatch allows")
        folded = folded or arguments[1] > 1
    }

    Swag.require(folded, "the scene keeps too few nodes to fold a level")
    for view in Views
    {
        let draws = culling.drawsOf(view)
        var count = 0_u32
        for bucket in draws.buckets
        {
            count += words[draws.arguments + bucket.index * 5 + 1]
        }

        Swag.require(count == Side * Side, Format.toString("view % keeps % of % casters", view, count, Side * Side))
    }
}
