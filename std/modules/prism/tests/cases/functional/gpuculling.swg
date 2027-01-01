#global private

using Core, Core.Math

// Returns the indexed draws and indexed indirect draws `pass` records, and the instances of its
// indexed draws.
func countDraws(pass: RecordedSubmission)->struct {direct: u32, indirect: u32, instances: u32}
{
    var result: #returntype
    for command in pass.commands
    {
        switch command.kind
        {
        case .DrawIndexed:
            result.direct    += 1
            result.instances += command.instances

        case .DrawIndexedIndirect:
            result.indirect += 1

        default:
            break
        }
    }

    return result
}

// Adds `count` instances of mesh `mesh` to `world` on a grid of sixteen columns, two units apart,
// from the `first` cell on, and returns their handles.
func addGrid(world: *RenderWorld, mesh: u32, first, count: u32)->Array!{InstanceHandle}
{
    var result: #returntype
    for index in first until first + count
    {
        let translation = Vector3{cast(f32, index % 16) * 2, 0, cast(f32, index / 16) * -2}
        result.add(world.add(mesh, Matrix4x4.createTranslation(translation)))
    }

    return result
}

// Requires that the culling records and mesh counts of `table`, and their GPU copy on `device`,
// match `world` slot for slot.
func requireCullMirror(device: *RecordingDevice, table: *const DrawTable, world: *const RenderWorld)
{
    let count = world.slotCount()
    Swag.require(table.cullRecords.count == count)
    var counts: Array!{u32}
    counts.resize(table.meshCounts.count)
    for slot in count
    {
        let expected = CullRecord.of(world, slot)
        Swag.require(Memory.bytesEqual(ref table.cullRecords[slot], ref expected))
        if expected.mesh != NoMesh and not (expected.flags & CullRecord.Deformed)
        {
            counts[cast(u64, expected.mesh) * 2 + (expected.flags & CullRecord.Mirrored)] += 1
        }
    }

    for expected, index in counts
    {
        Swag.require(table.meshCounts[index] == expected)
    }

    let bytes = device.contents[table.cullBuffer.buffer.id - 1]
    Swag.require(bytes.count >= count * #sizeof(CullRecord))
    Swag.require(Memory.compare(cast([*] const void, unwrap bytes.buffer), cast([*] const void, cast(*const void, table.cullRecords.storage())), count * #sizeof(CullRecord)) == 0)
}

// An empty world releases the CPU slot set without replaying its old change log.
// Its next world must build the same membership, including reused slot numbers.
#test
{
    let scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    discard addGrid(ref world, 0, 0, 128)
    let meshes: [1] bool = [false]
    let filter = CullFilter{active: true, meshes: meshes, revision: 1}
    var slots: CpuCullSlots
    slots.refresh(ref world, filter)
    Swag.require(slots.slots.count == world.slotCount() and slots.position.capacity >= world.slotCount())
    let membership = slots.membership

    world.clear()
    slots.refresh(ref world, filter)
    Swag.require(slots.membership != membership and slots.slots.capacity == 0 and
                 slots.position.capacity == 0 and slots.changes.capacity == 0)
    let emptyMembership = slots.membership
    slots.refresh(ref world, filter)
    Swag.require(slots.membership == emptyMembership and slots.cursor == world.changeCursor())

    world.extract(ref scene)
    let fresh = world.instanceOf(0)
    slots.refresh(ref world, filter)
    Swag.require(slots.slots.count == 1 and slots.slots[0] == fresh.slot)
    world.remove(fresh)
    slots.refresh(ref world, filter)
    Swag.require(slots.slots.capacity == 0 and slots.position.capacity == 0)
    let reused = world.add(0, Matrix4x4.createIdentity())
    slots.refresh(ref world, filter)
    Swag.require(slots.slots.count == 1 and slots.slots[0] == reused.slot)
}

// CPU culling alone does not keep a GPU culling mirror. A cluster cut can request the
// CPU copy independently, and changing either requirement rebuilds the correct records.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var table: DrawTable
    defer table.release(gpu)
    let scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    let grid = addGrid(ref world, 0, 0, 128)
    expect table.upload(gpu, ref world)
    Swag.require(not table.cullMirror and table.cullRecords.capacity == 0 and table.meshCounts.capacity == 0)
    let moved = Matrix4x4.createTranslation({0, 5, 0})
    world.setTransform(grid[0], moved)
    expect table.upload(gpu, ref world)
    requireMatrix(matrixOf(table.records[grid[0].slot].model), moved, 0)
    Swag.require(table.cullRecords.capacity == 0)

    expect table.upload(gpu, ref world, clusters: true)
    Swag.require(table.cullMirror and not table.cullCurrent and not table.cullBuffer.buffer.isValid())
    for slot in world.slotCount()
    {
        let expected = CullRecord.of(ref world, slot)
        Swag.require(Memory.bytesEqual(ref table.cullRecords[slot], ref expected))
    }

    world.setTransform(grid[0], Matrix4x4.createTranslation({0, 6, 0}))
    expect table.upload(gpu, ref world, clusters: true)
    let changed = CullRecord.of(ref world, grid[0].slot)
    Swag.require(Memory.bytesEqual(ref table.cullRecords[grid[0].slot], ref changed))
    expect table.upload(gpu, ref world)
    Swag.require(not table.cullMirror and table.cullRecords.capacity == 0 and table.meshCounts.capacity == 0)

    expect table.upload(gpu, ref world, true)
    requireCullMirror(ref device, ref table, ref world)
    expect table.upload(gpu, ref world)
    Swag.require(not table.cullMirror and table.cullRecords.capacity == 0 and not table.cullBuffer.buffer.isValid())

    world.extractStill(ref scene)
    expect table.upload(gpu, ref world)
    Swag.require(table.records.capacity == 0 and table.cullRecords.capacity == 0)
    expect table.upload(gpu, ref world, clusters: true)
    Swag.require(table.cullMirror and table.cullRecords.count == world.slotCount())
    expect table.upload(gpu, ref world, true)
    requireCullMirror(ref device, ref table, ref world)
}

// Unloading the last instance retires both tables and their staging storage, including
// paged descriptors. A later world must upload fresh draws and culling records.
#test
{
    var device: RecordingDevice
    device.featureSet.maxStorageBufferBytes = 4096
    let gpu: IDevice = ref device
    var table: DrawTable
    defer table.release(gpu)
    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    var world: RenderWorld
    world.extract(ref scene)
    discard addGrid(ref world, 0, 0, 160)
    expect table.upload(gpu, ref world, true)
    Swag.require(table.drawPages.active and table.cullPages.active and table.hasHierarchy())
    let drawBuffer = table.buffer.buffer
    let cullBuffer = table.cullBuffer.buffer
    requireCullMirror(ref device, ref table, ref world)

    world.clear()
    expect table.upload(gpu, ref world, true)
    Swag.require(device.kinds[drawBuffer.id - 1] == .Free and device.kinds[cullBuffer.id - 1] == .Free)
    Swag.require(not table.buffer.buffer.isValid() and not table.cullBuffer.buffer.isValid() and
                 not table.drawPages.active and not table.cullPages.active and not table.hasHierarchy())
    Swag.require(table.records.capacity == 0 and table.cullRecords.capacity == 0 and
                 table.tree.elements.capacity == 0 and table.tree.leafOf.capacity == 0 and
                 table.tree.parents.capacity == 0 and table.drawPages.entries.capacity == 0 and
                 table.cullPages.entries.capacity == 0)
    expect table.upload(gpu, ref world, false)

    world.extract(ref scene)
    discard addGrid(ref world, 0, 0, 4)
    expect table.upload(gpu, ref world, true)
    Swag.require(table.buffer.buffer.isValid() and table.cullBuffer.buffer.isValid() and table.records.count == 4)
    requireCullMirror(ref device, ref table, ref world)
}

// A dense table keeps its slot records current while the tree is unavailable. A completed
// build catches up with a small movement, and a burst invalidates an older topology.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var table: DrawTable
    defer table.release(gpu)
    let scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    let grid = addGrid(ref world, 0, 0, cast(u32, DrawTable.BackgroundTreeSlots))
    expect table.upload(gpu, ref world, true)
    Swag.require(not table.hasHierarchy() and table.treeBuild != null)
    requireCullMirror(ref device, ref table, ref world)

    (unwrap table.treeBuild).work.wait()
    world.setTransform(grid[0], Matrix4x4.createTranslation({0, 0.125, 0}))
    expect table.upload(gpu, ref world, true)
    Swag.require(table.hasHierarchy() and not table.treeBuild and table.tree.leafOf.count == world.slotCount())
    let leaf = table.tree.leafOf[grid[0].slot]
    let at = InstanceTree.HeaderElements + cast(u64, leaf) * 2
    Swag.require(table.tree.elements[at].y + table.tree.elements[at + 1].y >= world.boxes[grid[0].slot].center.y)
    let generation = table.tree.generation
    let prefix = world.slotCount()

    let burst = cast(u32, DrawTable.DenseCullChanges)
    discard addGrid(ref world, 0, cast(u32, world.slotCount()), burst)
    expect table.upload(gpu, ref world, true)
    Swag.require(table.hasHierarchy() and table.firstFlatSlot() == prefix and not table.treeBuild)
    requireCullMirror(ref device, ref table, ref world)

    expect table.upload(gpu, ref world, true)
    Swag.require(table.hasHierarchy() and table.treeBuild != null)
    table.treeBuild.work.wait()
    discard addGrid(ref world, 0, cast(u32, world.slotCount()), burst)
    expect table.upload(gpu, ref world, true)
    Swag.require(table.hasHierarchy() and table.firstFlatSlot() == prefix and not table.treeBuild)
    Swag.require(table.tree.generation == generation)
    requireCullMirror(ref device, ref table, ref world)

    expect table.upload(gpu, ref world, true)
    Swag.require(table.hasHierarchy() and table.treeBuild != null)
    table.treeBuild.work.wait()
    expect table.upload(gpu, ref world, true)
    Swag.require(table.hasHierarchy() and table.tree.generation == generation + 1)
    Swag.require(table.tree.leafOf.count == world.slotCount() and not table.treeBuild)
    Swag.require(table.firstFlatSlot() == world.slotCount())
    requireCullMirror(ref device, ref table, ref world)

    discard addGrid(ref world, 0, cast(u32, world.slotCount()), 1)
    expect table.upload(gpu, ref world, true)
    Swag.require(table.treeBuild != null)
    expect table.upload(gpu, ref world, false)
    Swag.require(not table.hasHierarchy() and not table.cullBuffer.buffer.isValid())

    // Emptying the world abandons any pending build without publishing its old tree.
    world.clear()
    expect table.upload(gpu, ref world, true)
    if let job = table.treeBuild
    {
        Swag.require(job.abandoned)
        job.work.wait()
    }
    expect table.upload(gpu, ref world, true)
    Swag.require(not table.treeBuild and table.records.capacity == 0 and table.cullRecords.capacity == 0)
    world.extract(ref scene)
    expect table.upload(gpu, ref world, true)
    requireCullMirror(ref device, ref table, ref world)
}

// Small arrivals inside the reserved capacity update both draw tables in place.
// A later growth preserves modified old transforms and all the new culling records.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var table: DrawTable
    defer table.release(gpu)
    let scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    let grid = addGrid(ref world, 0, 0, 128)
    expect table.upload(gpu, ref world, true)
    let draw = table.buffer.buffer
    let cull = table.cullBuffer.buffer
    let initial = world.slotCount()
    let moved = Matrix4x4.createTranslation({4, 7, 6})
    world.setTransform(grid[0], moved)

    discard addGrid(ref world, 0, cast(u32, initial), 20)
    expect table.upload(gpu, ref world, true)
    Swag.require(table.buffer.buffer == draw and table.cullBuffer.buffer == cull)
    requireCullMirror(ref device, ref table, ref world)

    discard addGrid(ref world, 0, cast(u32, world.slotCount()), 32)
    expect table.upload(gpu, ref world, true)
    Swag.require(table.buffer.buffer != draw and table.cullBuffer.buffer != cull)
    requireCullMirror(ref device, ref table, ref world)
    let records = device.contents[table.buffer.buffer.id - 1]
    let at = cast(u64, grid[0].slot) * #sizeof(Shading.DrawConstants)
    requireMatrix(matrixOf(table.records[grid[0].slot].model), moved, 0)
    Swag.require(Memory.compare((unwrap records.buffer) + at, ref table.records[grid[0].slot], #sizeof(Shading.DrawConstants)) == 0)
}

// The opaque passes draw every instance of a primitive that the GPU culls with one indirect draw,
// whatever the number of instances: the CPU records the same commands for 16 instances as for
// 256, and the culling pass dispatches one invocation per slot.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.mode = .Neutral
    renderer.settings.gpuCulling      = true
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)

    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    var recorded: u64
    for total in [16_u32, 256_u32]
    {
        discard addGrid(ref world, 0, cast(u32, world.slotCount()), total - cast(u32, world.slotCount()))
        var camera: OrbitCamera
        camera.fit(world.bounds())
        expect renderer.render(ref world, camera, target, {})

        let shading = device.lastPassInto(.Rgba16Float)
        let draws   = countDraws(shading)
        Swag.require(draws.direct == 0 and draws.indirect == 1)
        Swag.require(recorded == 0 or shading.commands.count == recorded)
        recorded = shading.commands.count
        Swag.require(renderer.recordedDraws.keys.count == 0)
        Swag.require(livePasses(ref renderer, "instance culling") == 1)

        let culling = ref renderer.gpuCulling
        Swag.require(culling.buckets.count == 1)
        Swag.require(culling.pass.constants.slotCount == total)
        Swag.require(culling.pass.groups == (total + 63) / 64)

        // The input holds the bucket's arguments with no instance, the start of its list after
        // them in the culled buffer, and the bucket of the cube's primitive, unmirrored only.
        let bucket = culling.buckets[0]
        let input  = culling.buffers[culling.current].data
        Swag.require(bucket.arguments == 0 and bucket.position == 5)
        Swag.require(input[0] == 36 and input[1] == 0 and input[4] == 0)
        Swag.require(input[5] == 5 and input[6] == 0 and input[7] == GpuCulling.NoBucket)
        Swag.require(culling.buffers[culling.current].outputCapacity >= 5 + total)
    }
}

// The GPU draws only the undeformed instances of opaque primitives drawn at full detail: a
// mirrored instance takes a bucket of its own, while a deformed instance and a transparent mesh
// stay with the CPU, which walks only their slots. The culling records follow every change of the
// world: additions, moves, mirroring, removals, and slots dropped from the end.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.mode = .Neutral
    renderer.settings.gpuCulling      = true
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)

    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    var glass = screenCube()
    scene.meshes.add(#move glass.meshes[0])
    scene.meshes[1].primitives[0].material = 1
    scene.materials.add(Material{baseColor: {0.2, 0.4, 0.8, 0.5}, alphaMode: .Blend})
    expect renderer.upload(ref scene)
    Swag.require(renderer.cullPrimitives.count == 2 and
                 renderer.cullPrimitives[0] and
                 not renderer.cullPrimitives[1])
    Swag.require(renderer.cullMeshes.count == 2 and renderer.cullMeshes[0] and not renderer.cullMeshes[1])

    var world: RenderWorld
    world.extract(ref scene)
    let grid     = addGrid(ref world, 0, 0, 8)
    let pane     = world.add(1, Matrix4x4.createTranslation({4, 0, 2}))
    let deformed = world.addDeformed(0, Matrix4x4.createTranslation({6, 0, 2}), jointCount: 1, weightCount: 0)
    let mirror   = world.add(0, Matrix4x4.createScale({-1, 1, 1}).multiplied(Matrix4x4.createTranslation({8, 0, 2})))
    var camera: OrbitCamera
    camera.fit(world.bounds())
    expect renderer.render(ref world, camera, target, {})

    let cpu = ref renderer.viewState.culling.cpuSlots
    Swag.require(cpu.slots.count == 2 and cpu.slots.contains(pane.slot) and cpu.slots.contains(deformed.slot))
    Swag.require(renderer.gpuCulling.buckets.count == 2)
    Swag.require(renderer.recordedDraws.keys.count == 1 and renderer.recordedDraws.transparentKeys.count == 1)
    var indirect: u32
    for pass in device.framePasses()
    {
        indirect += countDraws(pass).indirect
    }

    Swag.require(indirect == 4)
    requireCullMirror(ref device, renderer.drawTable(), ref world)

    // A moved instance, a mirrored one made plain, and a reused slot.
    world.setTransform(grid[0], Matrix4x4.createTranslation({0, 3, 0}))
    world.setTransform(mirror, Matrix4x4.createTranslation({8, 0, 2}))
    let second = grid[1]
    world.remove(second)
    let reused = world.add(1, Matrix4x4.createTranslation({2, 0, 4}))
    Swag.require(reused.slot == second.slot)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.gpuCulling.buckets.count == 1)
    Swag.require(renderer.viewState.culling.cpuSlots.slots.count == 3 and renderer.viewState.culling.cpuSlots.slots.contains(reused.slot))
    requireCullMirror(ref device, renderer.drawTable(), ref world)

    // Removing the last slots drops them from the end of the world.
    world.remove(mirror)
    world.remove(deformed)
    world.remove(pane)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(world.slotCount() == 8)
    Swag.require(renderer.viewState.culling.cpuSlots.slots.count == 1 and renderer.viewState.culling.cpuSlots.slots[0] == reused.slot)
    requireCullMirror(ref device, renderer.drawTable(), ref world)
    Swag.require(renderer.drawTable().meshCounts[0] == 7)

    // A frame culled on the CPU releases the GPU copy, which the next frame culled on the GPU
    // writes whole, even though the world did not change.
    renderer.settings.gpuCulling = false
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not renderer.drawTable().cullBuffer.buffer.isValid())
    renderer.settings.gpuCulling = true
    expect renderer.render(ref world, camera, target, {})
    requireCullMirror(ref device, renderer.drawTable(), ref world)
}

// The G-buffer pass reads the previous transform of each instance by slot, so that its draws of
// one primitive merge. The table keeps the transform of the frame before: the moved instance's
// old one on the frame after the move, its new one on the frame after that.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.screenSpace.enabled = true
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)

    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let grid = addGrid(ref world, 0, 0, 4)
    var camera: OrbitCamera
    camera.fit(world.bounds())

    func gbufferDraws(device: *RecordingDevice)->struct {direct: u32, indirect: u32, instances: u32}
    {
        for submission in device.submissions.reversed()
        {
            let first = submission.commands[0]
            if first.kind == .BeginPass and device.targetDescs[first.target.id - 1].format == .Rgb10A2
            {
                return countDraws(submission)
            }
        }

        Swag.require(false, "no frame draws a G-buffer")
        return {0, 0, 0}
    }

    func requirePrevious(device: *RecordingDevice, renderer: *Renderer, expected: [..] const Matrix4x4)
    {
        let table = ref renderer.previousTransforms
        Swag.require(table.models.count == expected.count)
        let bytes = device.contents[table.buffer.buffer.id - 1]
        for model, slot in expected
        {
            Swag.require(Memory.bytesEqual(ref table.models[slot], model))
            Swag.require(Memory.compare(cast([*] const void, (unwrap bytes.buffer) + slot * #sizeof(Matrix4x4)), cast([*] const void, cast(*const void, model)), #sizeof(Matrix4x4)) == 0)
        }
    }

    expect renderer.render(ref world, camera, target, {})
    let draws = gbufferDraws(ref device)
    Swag.require(draws.direct == 1 and draws.instances == 4 and draws.indirect == 0)

    var placed: [4] Matrix4x4
    for slot in 4
    {
        placed[slot] = world.transforms[slot]
    }

    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.temporal.valid)
    requirePrevious(ref device, ref renderer, placed)

    let moved = Matrix4x4.createTranslation({0, 1, 0})
    world.setTransform(grid[0], moved)
    expect renderer.render(ref world, camera, target, {})
    requirePrevious(ref device, ref renderer, placed)

    expect renderer.render(ref world, camera, target, {})
    var after = placed
    after[0] = moved
    requirePrevious(ref device, ref renderer, after)

    // Another instance in the slot has no older place: its record says so for the frame, then gives its place.
    world.remove(grid[3])
    let other = world.add(world.meshes[0], Matrix4x4.createTranslation({0, 2, 0}))
    Swag.require(other.slot == grid[3].slot)
    expect renderer.render(ref world, camera, target, {})
    after[3] = world.transforms[3]
    var fresh = after
    fresh[3].m[3, 3] = 0
    requirePrevious(ref device, ref renderer, fresh)
    expect renderer.render(ref world, camera, target, {})
    requirePrevious(ref device, ref renderer, after)

    // With the instances culled on the GPU, the G-buffer pass draws them indirectly too.
    renderer.settings.gpuCulling = true
    expect renderer.render(ref world, camera, target, {})
    let culled = gbufferDraws(ref device)
    Swag.require(culled.direct == 0 and culled.indirect == 1)
    renderer.settings.samples = 1
    renderer.settings.gpuOcclusion = true
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.gpuCulling.visibility.isValid())

    // An empty world releases this view's staging and GPU table. A later instance
    // receives a fresh table instead of reusing the history of the removed slots.
    for index in 3
    {
        world.remove(grid[index])
    }
    world.remove(other)
    Swag.require(world.slotCount() == 0)
    expect renderer.render(ref world, camera, target, {})
    let table = ref renderer.previousTransforms
    Swag.require(not table.buffer.buffer.isValid() and table.models.capacity == 0 and
                 table.recent.capacity == 0 and table.changes.capacity == 0 and
                 table.dirty.indices.capacity == 0 and table.dirty.runs.capacity == 0)
    Swag.require(not renderer.drawTable().buffer.buffer.isValid() and
                 not renderer.drawTable().cullBuffer.buffer.isValid())
    Swag.require(renderer.gpuCulling.buffers.isEmpty() and not renderer.gpuCulling.visibility.isValid() and
                 renderer.gpuCulling.cut.frames.isEmpty() and not renderer.gpuCulling.history)

    let freshInstance = world.add(0, Matrix4x4.createTranslation({0, 3, 0}))
    expect renderer.render(ref world, camera, target, {})
    Swag.require(table.buffer.buffer.isValid() and table.models.count == 1)
    Swag.require(table.models[freshInstance.slot].m[3, 3] == 0)
    Swag.require(not renderer.gpuCulling.buffers.isEmpty())
}

// With occlusion, a frame culls in two phases: the culling pass, the depth prepass, the passes
// that build the depth pyramid, the second culling pass and a second prepass. Each bucket has a
// second list after the first ones. The first frame, a frame after a cut, after the visibility
// words grew, or after a frame that did not occlude, has no history; the others read the words
// the frame before wrote. A multisampled scene occludes only on a device that reads its depth.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.mode = .Neutral
    renderer.settings.gpuCulling      = true
    renderer.settings.samples         = 1
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)

    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    discard addGrid(ref world, 0, 0, 32)
    var camera: OrbitCamera
    camera.fit(world.bounds())

    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.gpuCulling.occludes and renderer.gpuCulling.buckets.count == 1)
    Swag.require(livePasses(ref renderer, "instance culling") == 1 and livePasses(ref renderer, "instance occlusion") == 1)
    Swag.require(livePasses(ref renderer, "occlusion depth pyramid") == 2 and livePasses(ref renderer, "depth prepass, second phase") == 1)
    Swag.require(renderer.gpuCulling.pass.constants.phase == .First and renderer.gpuCulling.pass.constants.history == 0)
    Swag.require(renderer.gpuCulling.secondPass.constants.phase == .Second)
    Swag.require(renderer.gpuCulling.secondPass.constants.viewSize[0] == 64 and renderer.gpuCulling.secondPass.constants.pyramidSize[0] == 32)
    Swag.require(renderer.gpuCulling.visibilityCapacity >= 32)

    // The arguments of the two lists, then where each starts: the second after every first one.
    let bucket = renderer.gpuCulling.buckets[0]
    let input  = renderer.gpuCulling.buffers[renderer.gpuCulling.current].data
    Swag.require(bucket.arguments == 0 and bucket.secondArguments == 5)
    Swag.require(bucket.position == 10 and bucket.secondPosition == 10 + 32)
    Swag.require(input[0] == 36 and input[5] == 36 and input[10] == 10 and input[11] == 42)
    Swag.require(renderer.gpuCulling.buffers[renderer.gpuCulling.current].outputCapacity >= 10 + 64)

    // The pyramid of six levels takes two dispatches. The second prepass draws one indirect draw
    // a bucket.
    var indirect: u32
    for pass in device.framePasses()
    {
        indirect += countDraws(pass).indirect
    }

    Swag.require(indirect == 3)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.gpuCulling.pass.constants.history == 1)

    // A cut forgets the visibility, so does a frame culled against the frustum alone.
    renderer.viewState.restart()
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.gpuCulling.pass.constants.history == 0)
    renderer.settings.gpuOcclusion = false
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not renderer.gpuCulling.occludes and renderer.gpuCulling.pass.constants.phase == .FrustumOnly)
    Swag.require(livePasses(ref renderer, "instance occlusion") == 0 and livePasses(ref renderer, "depth prepass, second phase") == 0)
    renderer.settings.gpuOcclusion = true
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.gpuCulling.occludes and renderer.gpuCulling.pass.constants.history == 0)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.gpuCulling.pass.constants.history == 1)

    // Words grown for more slots hold no visibility.
    discard addGrid(ref world, 0, 32, cast(u32, renderer.gpuCulling.visibilityCapacity))
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.gpuCulling.pass.constants.history == 0 and renderer.gpuCulling.visibilityCapacity >= world.slotCount())

    // A multisampled scene: only where the device reads the depth of its sample count.
    renderer.settings.samples = 4
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not renderer.gpuCulling.occludes)
    device.featureSet.sampledDepthSamples = 1 | 4
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.gpuCulling.occludes)
    Swag.require(livePasses(ref renderer, "depth prepass, second phase") == 1)
}

// Returns the indexed and indexed indirect draws, and the commands, that the shadow passes of
// the submissions of `device` from `first` on record: the passes that begin by drawing depth alone.
func shadowDraws(device: *const RecordingDevice, first: u64)->struct {direct: u32, indirect: u32, commands: u64}
{
    var result: #returntype
    for index in first until device.submissions.count
    {
        let submission = ref device.submissions[index]
        if submission.commands.isEmpty() or submission.commands[0].kind != .BeginDepthPass
        {
            continue
        }

        let draws = countDraws(deref submission)
        result.direct   += draws.direct
        result.indirect += draws.indirect
        result.commands += submission.commands.count
    }

    return result
}

// Makes `renderer` cull on the GPU and draw `scene`, and `world` place its lights: a sun and a
// spot light, without instances.
func prepareShadowCulling(renderer: *Renderer, world: *RenderWorld, scene: *const Scene)
{
    renderer.settings.gpuCulling   = true
    renderer.settings.gpuOcclusion = false
    expect renderer.upload(scene)

    world.extract(scene)
    let sun = Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0.5}, {0, 1, 0}).inverted()
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)
    discard world.addLight(Light{kind: .Spot, intensity: 50, range: 40}, Matrix4x4.createLookAt({8, 12, -8}, {8, 0, -8}, {0, 0, 1}).inverted())
}

// The shadow passes draw every caster the GPU culls with one indirect draw a primitive, whatever
// the number of instances: the CPU records the same commands for 16 instances as for 256, and one
// culling pass tests every slot against every shadow view, one row of the dispatch a view.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var world: RenderWorld
    prepareShadowCulling(ref renderer, ref world, ref scene)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)

    var recorded: u64
    var grid:     Array!{InstanceHandle}
    for total in [16_u32, 256_u32]
    {
        grid.add(addGrid(ref world, 0, cast(u32, world.slotCount()), total - cast(u32, world.slotCount())).toSlice())
        var camera: OrbitCamera
        camera.fit(world.bounds())
        let first = device.submissions.count
        expect renderer.render(ref world, camera, target, {})

        // Every view is drawn again, as the world changed: the cascades and the spot light.
        let views   = cast(u32, renderer.shadows.viewCount)
        let culling = ref renderer.viewState.shadowCulling
        Swag.require(views >= 2, Format.toString("% shadow views", views))
        Swag.require(culling.active and culling.buckets.count == 1 and culling.ordered.isEmpty())
        Swag.require(livePasses(ref renderer, "shadow culling") == 1)
        with culling.pass
        {
            Swag.require(.constants.phase == .ShadowViews and .constants.viewCount == views)
            Swag.require(.constants.slotCount == total and .groups == (total + 63) / 64)
            Swag.require(.constants.blocks() == views)
        }

        for index in views
        {
            Swag.require(renderer.shadows.views[index].items.isEmpty())
            let draws = culling.drawsOf(index)
            Swag.require(draws.buckets.count == 1 and draws.arguments == cast(u32, index) * 5)
            Swag.require(draws.position == views * 5 + cast(u32, index) * total)
        }

        // The input holds the arguments of the bucket in each view, where each view's list
        // starts, the bucket of the cube, mirrored or not, then the planes of each view.
        let input = culling.buffers[culling.current].data
        let lists = views * 5
        Swag.require(input[0] == 36 and input[1] == 0 and input[5] == 36)
        Swag.require(input[lists] == lists and input[lists + 1] == lists + total)
        Swag.require(input[lists + views] == 0 and input[lists + views + 1] == 0)
        Swag.require(culling.buffers[culling.current].outputCapacity >= lists + views * total)

        let draws = shadowDraws(ref device, first)
        Swag.require(draws.direct == 0 and draws.indirect == views)
        Swag.require(recorded == 0 or draws.commands == recorded)
        recorded = draws.commands
    }

    // Empty views retire the shadow lists, then rebuild them when casters return.
    let culling = ref renderer.viewState.shadowCulling
    Swag.require(not culling.buffers.isEmpty())
    world.clear()
    var camera: OrbitCamera
    expect renderer.render(ref world, camera, target, {})
    Swag.require(culling.buffers.isEmpty() and culling.buffers.capacity == 0)
    Swag.require(culling.ordered.capacity == 0 and culling.cpuSlots.slots.capacity == 0)
    world.extract(ref scene)
    let sun = Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0.5}, {0, 1, 0}).inverted()
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)
    discard world.addLight(Light{kind: .Spot, intensity: 50, range: 40}, Matrix4x4.createLookAt({8, 12, -8}, {8, 0, -8}, {0, 0, 1}).inverted())
    grid.clear()
    grid.add(addGrid(ref world, 0, 0, 16).toSlice())
    camera.fit(world.bounds())
    expect renderer.render(ref world, camera, target, {})
    Swag.require(culling.active and not culling.buffers.isEmpty() and livePasses(ref renderer, "shadow culling") == 1)

    // Without the shadow sub-option, the CPU culls and draws every caster again.
    renderer.settings.gpuShadowCulling = false
    world.setTransform(grid[0], Matrix4x4.createTranslation({0, 1, 0}))
    camera.fit(world.bounds())
    let first = device.submissions.count
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not renderer.viewState.shadowCulling.active and livePasses(ref renderer, "shadow culling") == 0)
    let draws = shadowDraws(ref device, first)
    Swag.require(draws.direct > 0 and draws.indirect == 0)
}

// The GPU casts the primitives it culls for the camera, but for those whose material filters
// light: those cast through the thin-caster pass from the CPU. The CPU culls the casters of the
// slots of a deformed instance or of a mesh with a primitive the GPU does not draw, in slot order,
// and keeps only their primitives the GPU does not draw.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()

    // A cube of a thin surface that transmits light, and a mesh of a cube and a blended cube.
    var thin = screenCube()
    scene.meshes.add(#move thin.meshes[0])
    scene.meshes[1].primitives[0].material = 1
    scene.materials.add(Material{baseColor: {0.4, 0.8, 0.4, 1}, metallic: 0, diffuseTransmission: {factor: 1}})
    var pair = screenCube()
    var pane = pair.meshes[0].primitives[0]
    pane.material = 2
    pair.meshes[0].primitives.add(#move pane)
    scene.meshes.add(#move pair.meshes[0])
    scene.materials.add(Material{baseColor: {0.2, 0.4, 0.8, 0.5}, alphaMode: .Blend})

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var world: RenderWorld
    prepareShadowCulling(ref renderer, ref world, ref scene)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    Swag.require(renderer.materials[1].filtersLight and not renderer.materials[1].transparent)

    let grid     = addGrid(ref world, 0, 0, 6)
    let deformed = world.addDeformed(0, Matrix4x4.createTranslation({4, 0, 2}), jointCount: 1, weightCount: 0)
    let glass    = world.add(1, Matrix4x4.createTranslation({6, 0, 2}))
    let mixed    = world.add(2, Matrix4x4.createTranslation({8, 0, 2}))
    var camera: OrbitCamera
    camera.fit(world.bounds())
    expect renderer.render(ref world, camera, target, {})

    let culling = ref renderer.viewState.shadowCulling
    Swag.require(culling.primitives.count == 4)
    Swag.require(culling.primitives[0] and
                 not culling.primitives[1] and
                 culling.primitives[2] and
                 not culling.primitives[3])
    Swag.require(culling.meshes[0] and not culling.meshes[1] and not culling.meshes[2])
    Swag.require(culling.ordered.count == 3)
    Swag.require(culling.ordered[0] == deformed.slot and
                 culling.ordered[1] == glass.slot and
                 culling.ordered[2] == mixed.slot)

    // The cube's buckets: the plain one and the first cube of the mixed mesh.
    Swag.require(culling.buckets.count == 2)
    Swag.require(culling.buckets[0].primitive == 0 and culling.buckets[1].primitive == 2)
    Swag.require(culling.buckets[1].offset == cast(u32, grid.count))

    // The CPU keeps the deformed cube, the thin cube and the pane wherever they cast.
    var kept: [4] u32
    for index in renderer.shadows.viewCount
    {
        for item in renderer.shadows.views[index].items
        {
            kept[item.primitive] += 1
            Swag.require(item.instance != grid[0].slot)
        }
    }

    Swag.require(kept[0] > 0 and kept[1] > 0 and kept[2] == 0 and kept[3] > 0)

    // A removed glass slot leaves the CPU's slots.
    world.remove(glass)
    expect renderer.render(ref world, camera, target, {})
    let after = ref renderer.viewState.shadowCulling.ordered
    Swag.require(after.count == 2 and after[1] == mixed.slot)
}

// A material that casts only its front faces stays on the GPU while the world places its mesh with
// one winding. An instance that mirrors it brings a second one, which a shared bucket cannot hold:
// the CPU draws both until that instance leaves. A double-sided material has no winding to keep.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    var both = screenCube()
    scene.meshes.add(#move both.meshes[0])
    scene.meshes[0].primitives[0].material = 1
    scene.meshes[1].primitives[0].material = 2
    scene.materials.add(Material{frontFaceShadow: true})
    scene.materials.add(Material{frontFaceShadow: true, doubleSided: true})

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var world: RenderWorld
    prepareShadowCulling(ref renderer, ref world, ref scene)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)

    discard addGrid(ref world, 0, 0, 4)
    discard addGrid(ref world, 1, 4, 4)
    discard world.add(1, Matrix4x4.createScale({-1, 1, 1}))
    var camera: OrbitCamera
    camera.fit(world.bounds())
    expect renderer.render(ref world, camera, target, {})
    let culling = ref renderer.viewState.shadowCulling
    Swag.require(culling.active and culling.primitives[0] and culling.primitives[1])
    Swag.require(culling.ordered.isEmpty())

    let mirror = world.add(0, Matrix4x4.createScale({-1, 1, 1}))
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not culling.primitives[0] and culling.primitives[1])
    var windings: [2] bool
    for index in renderer.shadows.viewCount
    {
        for item in renderer.shadows.views[index].items where item.primitive == 0
        {
            windings[item.instance == mirror.slot ? 1 : 0] = true
        }
    }

    Swag.require(windings[0] and windings[1], "the CPU does not draw both windings")

    world.remove(mirror)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(culling.primitives[0] and culling.ordered.isEmpty())
}

// A visible classic draw still uses the cluster root for the GPU decision.
// Refresh neither its finer children nor roots evicted since the report.
#test
{
    var device:    RecordingDevice
    let gpu:       IDevice = ref device
    var streaming: MeshStreaming
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.primitives.add({levelCount: 1})
    renderer.meshStreaming = ref streaming
    defer renderer.meshStreaming = null
    streaming.byPrimitive.add(0)
    streaming.meshes.resize(1)
    let dag = ref streaming.meshes[0].clusters
    dag.groups.add({childCount: 1})
    dag.groups.add({firstChild: 1, childCount: 2})
    dag.clusters.add({resident: true})
    dag.clusters.add({resident: true, priority: 2})
    dag.clusters.add({})

    var frame: ClusterCutFrame
    frame.casters.add({primitive: 0, room: 3, camera: true})
    var header: [GpuClusterCut.HeaderWords] u32
    var report: [GpuClusterCut.FeedbackWords] u32 = [1, 0, 0, 0, 1, 0, 0, 0]
    streaming.plans = MeshStreaming.RetainedPlans + 1
    renderer.readSeedFeedback(ref frame, header, report)
    Swag.require(dag.clusters[0].needed == 0 and dag.clusters[2].needed == 0)
    Swag.require(dag.clusters[1].needed == streaming.plans and dag.clusters[1].priority == 2)

    report[0]       = 0
    streaming.plans += 1
    renderer.readSeedFeedback(ref frame, header, report)
    Swag.require(dag.clusters[1].needed == streaming.plans - 1)
}

// A late report of missing detail must repair the affected levels even if the
// upload was already published. A camera cut never marks a shadow level.
#test
{
    var device:    RecordingDevice
    let gpu:       IDevice = ref device
    var streaming: MeshStreaming
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    streaming.byPrimitive.add(0)
    streaming.meshes.resize(1)
    renderer.meshStreaming = ref streaming
    renderer.shadows.virtual.geometry.add({resident: 2, clusters: 8})
    var frame: ClusterCutFrame
    frame.casters.add({primitive: 0, room: 8, camera: true, stamp: 8, resident: 2, paged: true})
    var header: [GpuClusterCut.HeaderWords] u32
    let report: [GpuClusterCut.FeedbackWords] u32 = [0, 0, 0, 0, 0, 4, 16, 0]
    renderer.readSeedFeedback(ref frame, header, report)
    Swag.require(not renderer.shadows.virtual.geometry[0].tracked and not renderer.shadows.virtual.geometry[0].dirty)
    frame.casters[0].camera = false
    renderer.readSeedFeedback(ref frame, header, report)
    Swag.require(renderer.shadows.virtual.geometry[0].tracked and
                 renderer.shadows.virtual.geometry[0].missing == 4 and
                 renderer.shadows.virtual.geometry[0].classic == 16 and
                 not renderer.shadows.virtual.geometry[0].dirty)
    renderer.shadows.virtual.geometry[0].clusters += 1
    renderer.readSeedFeedback(ref frame, header, report)
    Swag.require(renderer.shadows.virtual.geometry[0].dirty == 4)
    renderer.shadows.virtual.geometry[0].resident -= 1
    renderer.readSeedFeedback(ref frame, header, report)
    Swag.require(renderer.shadows.virtual.geometry[0].dirty == 20)

    // Instances without room for their clusters only draw their own levels again.
    renderer.shadows.virtual.geometry[0].dirty = 0
    renderer.readSeedFeedback(ref frame, header, [0, 1, 9, 0, 0, 0, 0, 2])
    Swag.require(renderer.shadows.virtual.geometry[0].dirty == 2 and renderer.shadows.virtual.fallbackCasters.isEmpty())
    renderer.meshStreaming = null
}

// The pools of the gated values stay within a share of the device, and a pool at that limit has no
// shortage to repair: the shadow cache stays, and the frames do not count as short.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    Swag.require(GpuClusterCut.gatedPoolLimit({}) == Swag.U64.Max)

    renderer.deviceMemory = {}
    renderer.deviceMemory.heapCount = 1
    renderer.deviceMemory.heaps[0]  = {size: 2_u64 << 30, budget: 2_u64 << 30, deviceLocal: true}
    let limit = GpuClusterCut.gatedPoolLimit(renderer.deviceMemory)
    Swag.require(limit == 4 * 1024 * 1024)

    // Two million slots of a hundred words would take more than a third of this device.
    let visibility = GpuClusterCut.visibilityLimit(renderer.deviceMemory)
    Swag.require(visibility == 32 * 1024 * 1024 and GpuClusterCut.visibilityLimit({}) == Swag.U64.Max)
    Swag.require(not GpuClusterCut.visibilityFits(0, 2_000_000, 98, visibility))
    Swag.require(GpuClusterCut.visibilityFits(visibility, 2_000_000, 0, visibility))
    Swag.require(GpuClusterCut.visibilityFits(visibility - 1000, 10, 100, visibility))
    Swag.require(not GpuClusterCut.visibilityFits(visibility - 999, 10, 100, visibility))
    Swag.require(not GpuClusterCut.visibilityFits(visibility + 1, 0, 0, visibility))

    // The views the CPU queues stay within the same limit, whatever the number of casters: a mesh
    // too large for what is left lets a smaller one in, and the next frame starts over.
    let culling = ref renderer.gpuCulling
    var queued  = 0_u64
    while culling.reserveClusterView(100, 1000, limit)
    {
        culling.clusterViews.add({})
        queued += 1
    }

    Swag.require(queued == limit / GpuClusterCut.queuedViewWords(100, 1000) and culling.clusterViewWords <= limit)
    Swag.require(culling.reserveClusterView(1, 1, limit))
    culling.clusterViews.clear()
    Swag.require(culling.reserveClusterView(100, 1000, limit))

    var frame = ClusterCutFrame{casterPoolWords: limit, casterPoolFull: limit * 32}
    var header: [GpuClusterCut.HeaderWords] u32
    header[GpuClusterCut.CasterPoolWord] = cast(u32, limit * 8)
    renderer.readSeedFeedback(ref frame, header, [])
    Swag.require(renderer.viewState.gpuCulling.overflows == 0 and not renderer.shadows.virtual.redrawAll)

    frame.casterPoolWords = limit / 2
    renderer.readSeedFeedback(ref frame, header, [])
    Swag.require(renderer.viewState.gpuCulling.overflows == 1 and renderer.shadows.virtual.redrawAll)

    // The seeds have a limit of their own. The instances past it draw classic levels, shadows
    // included, without a repair at each frame; below it, the same report is a shortage.
    let seeds = GpuClusterCut.gatedSeedLimit(renderer.deviceMemory)
    Swag.require(seeds * GpuClusterCut.ResolvedWords <= limit * 2 and GpuClusterCut.gatedSeedLimit({}) == Swag.U64.Max)
    renderer.shadows.virtual.redrawAll = false
    var seeded = ClusterCutFrame{gatedSeeds: seeds, seedsFull: seeds * 32}
    var short: [GpuClusterCut.HeaderWords] u32
    short[GpuClusterCut.SeedsWord]    = cast(u32, seeds * 8)
    short[GpuClusterCut.UnseededWord] = GpuClusterCut.ShadowFallback | 1
    renderer.readSeedFeedback(ref seeded, short, [])
    Swag.require(renderer.viewState.gpuCulling.overflows == 1 and not renderer.shadows.virtual.redrawAll)

    // Nor are the pages of a caster drawn again, unless its buckets lacked room, which can grow.
    let virtual = ref renderer.shadows.virtual
    renderer.shadows.castersShort = false
    seeded.casters.add({primitive: 5, room: 2, camera: false})
    renderer.readSeedFeedback(ref seeded, short, [3, 7, 1, 0, 0, 0, 0, 0])
    Swag.require(not virtual.fallbackCasters.contains(5) and not virtual.redrawAll and not renderer.shadows.castersShort)
    renderer.readSeedFeedback(ref seeded, short, [3, 7, 4, 0, 0, 0, 0, 0])
    Swag.require(virtual.fallbackCasters.contains(5) and renderer.shadows.castersShort)

    // Seeds below their limit get more room even when the values are at theirs: only the pages of the casters without seeds are drawn again.
    seeded.gatedSeeds      = seeds / 2
    seeded.casterPoolWords = limit
    seeded.casters[0]      = {primitive: 6, room: 2, camera: false}
    renderer.readSeedFeedback(ref seeded, short, [3, 7, 1, 0, 0, 0, 0, 0])
    Swag.require(virtual.fallbackCasters.contains(6) and not virtual.redrawAll)
    seeded.casterPoolWords = 0

    virtual.redrawAll = false
    renderer.viewState.gpuCulling.overflows = 1
    seeded.casters.clear()
    seeded.gatedSeeds = seeds / 2
    renderer.readSeedFeedback(ref seeded, short, [])
    Swag.require(renderer.viewState.gpuCulling.overflows == 2 and renderer.shadows.virtual.redrawAll)
}

// A small buffer grows by half, a large one by a bounded room. The cut buffer of a slot gives a large
// room back once enough frames in a row used less than half of it, their tail included.
#test
{
    const Large = GpuCullBuffer.GrowthWords
    Swag.require(expect GpuCullBuffer.grownWords(10_000, Swag.U32.Max) == 15_000)
    Swag.require(expect GpuCullBuffer.grownWords(Large * 10, Swag.U32.Max) == Large * 11)
    Swag.require(expect GpuCullBuffer.grownWords(Large * 32, Swag.U32.Max) == Large * 34)
    Swag.require(expect GpuCullBuffer.grownWords(Large * 10, Large * 10) == Large * 10)

    var frame = ClusterCutBuffer{capacity: Large * 10}
    for _ in ClusterCutBuffer.SpareFrames - 1
    {
        Swag.require(not frame.isSpare(Large))
    }

    Swag.require(not frame.isSpare(Large * 6) and not frame.isSpare(Large), "a frame that uses the room did not start over")
    for _ in ClusterCutBuffer.SpareFrames - 2
    {
        Swag.require(not frame.isSpare(Large))
    }

    Swag.require(frame.isSpare(Large))
    frame.tailWords = Large * 5
    frame.spare = 0
    for _ in ClusterCutBuffer.SpareFrames * 2
    {
        Swag.require(not frame.isSpare(Large))
    }

    frame = {capacity: Large}
    for _ in ClusterCutBuffer.SpareFrames * 2
    {
        Swag.require(not frame.isSpare(1))
    }
}

// The culling feedback grows rooms for both kinds of view. A camera shortage leaves the
// virtual shadow cache ready to use even when the camera and shadow views share seed room.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var frame           = ClusterCutFrame{gatedSeeds: 8, seedsFull: 32, gatedPool: 8, poolFull: 32,
                                          casterPoolWords: 8, casterPoolFull: 32}
    frame.casters.add({primitive: 0, room: 2, camera: true})
    var camera: [GpuClusterCut.HeaderWords] u32
    camera[GpuClusterCut.UnseededWord]   = 2
    camera[GpuClusterCut.SeedsWord]      = 10
    camera[GpuClusterCut.CameraPoolWord] = 12
    let feedback: [GpuClusterCut.FeedbackWords] u32 = [1, 1, 3, 0, 0, 0, 0, 0]
    renderer.readSeedFeedback(ref frame, camera, feedback)
    with ref renderer.viewState.gpuCulling
    {
        Swag.require(.overflowCameras == 1 and .overflowSeeds == 2 and .overflows == 1)
        Swag.require(.cameraRoom(0).of(0) > 2 and not renderer.shadows.virtual.redrawAll)
    }

    frame.casters.clear()
    var shadow: [GpuClusterCut.HeaderWords] u32
    shadow[GpuClusterCut.UnseededWord] = GpuClusterCut.ShadowFallback | 1
    renderer.readSeedFeedback(ref frame, shadow, [])
    with ref renderer.viewState.gpuCulling
    {
        Swag.require(.overflowSeeds == 1 and .overflows == 2 and renderer.shadows.virtual.redrawAll)
    }

    renderer.shadows.virtual.redrawAll   = false
    shadow[GpuClusterCut.UnseededWord]   = 0
    shadow[GpuClusterCut.CasterPoolWord] = 12
    renderer.readSeedFeedback(ref frame, shadow, [])
    with ref renderer.viewState.gpuCulling
    {
        Swag.require(.overflowSeeds == 0 and .overflows == 3 and renderer.shadows.virtual.redrawAll)
    }

    renderer.shadows.virtual.redrawAll = false
    frame.casters.add({primitive: 3, room: 2, camera: false})
    renderer.readSeedFeedback(ref frame, shadow, feedback)
    Swag.require(renderer.shadows.virtual.fallbackCasters.contains(3))
    Swag.require(not renderer.shadows.virtual.redrawAll)

    frame.casters.clear()
    frame.casters.add({primitive: 4, room: 2, camera: false})
    shadow[GpuClusterCut.UnseededWord]   = GpuClusterCut.ShadowFallback | 1
    shadow[GpuClusterCut.CasterPoolWord] = 0
    let unseeded: [GpuClusterCut.FeedbackWords] u32 = [0, 1, 0, 0, 0, 0, 0, 0]
    renderer.readSeedFeedback(ref frame, shadow, unseeded)
    Swag.require(renderer.shadows.virtual.fallbackCasters.contains(4))
    Swag.require(not renderer.shadows.virtual.redrawAll)

    // The frames between two draws of the pages ask for few seeds, and do not shrink their room.
    frame.casters.clear()
    frame.retainsShadows = true
    Swag.init(ref shadow, 1)
    let seedRoom = ref renderer.viewState.gpuCulling.seedRoom
    let kept     = seedRoom.room
    for _ in MeasuredRoom.DecayFrames * 2
    {
        renderer.readSeedFeedback(ref frame, shadow, [])
    }

    Swag.require(seedRoom.room == kept, "pages that wait shrink the room of the seeds")
    frame.retainsShadows = false
    for _ in MeasuredRoom.DecayFrames
    {
        renderer.readSeedFeedback(ref frame, shadow, [])
    }

    Swag.require(seedRoom.room < kept)
}

// The CPU casters stay listed in slot order as slots join and leave, and the list is built again
// only then: moving or posing an instance of the set keeps it.
#test
{
    var scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    var handles: Array!{InstanceHandle}
    for index in 40
    {
        let place = Matrix4x4.createTranslation({cast(f32, index), 0, 0})
        handles.add(index % 3 ? world.add(0, place) : world.addDeformed(0, place, 0, 2))
    }

    var culling: ShadowCulling
    culling.active   = true
    culling.revision = 1
    culling.primitives.add(true)
    culling.meshes.add(true)

    func requireSelected(culling: *ShadowCulling, world: *const RenderWorld)
    {
        var expected: Array!{u32}
        for slot in world.slotCount() where world.meshes[slot] != NoMesh and (world.isDeformed(slot) or world.isMoving(slot))
        {
            expected.add(cast(u32, slot))
        }

        Swag.require(culling.select(world).slots == expected.toSlice(), "the casters are not those of the set, in slot order")
    }

    requireSelected(ref culling, ref world)
    let first = culling.cpuSlots.membership

    // Moving and posing members of the set.
    world.setMorphWeights(handles[3], [0.5_f32, 0.25])
    world.setTransform(handles[9], Matrix4x4.createTranslation({0, 5, 0}))
    requireSelected(ref culling, ref world)
    Swag.require(culling.cpuSlots.membership == first and culling.orderedAt == first)

    // A still instance starts to move and joins.
    world.setTransform(handles[1], Matrix4x4.createTranslation({0, 6, 0}))
    requireSelected(ref culling, ref world)
    Swag.require(culling.cpuSlots.membership != first)

    // One leaves, and its slot goes to one that stays out, then one from the end leaves.
    world.remove(handles[6])
    requireSelected(ref culling, ref world)
    discard world.add(0, Matrix4x4.createIdentity())
    requireSelected(ref culling, ref world)
    world.remove(handles[39])
    requireSelected(ref culling, ref world)

    // One leaves as another joins between two selections: the count stays, the list does not.
    let count = culling.ordered.count
    world.remove(handles[0])
    world.setTransform(handles[22], Matrix4x4.createTranslation({0, 7, 0}))
    requireSelected(ref culling, ref world)
    Swag.require(culling.ordered.count == count)

    // After a release, the next selection starts over.
    var device: RecordingDevice
    culling.release(ref device)
    Swag.require(culling.ordered.isEmpty())
    requireSelected(ref culling, ref world)

    // A new filter leaves the still instances of a mesh the GPU does not draw to the CPU.
    culling.meshes[0] = false
    culling.revision  = 2
    Swag.require(culling.select(ref world).slots.count == world.instanceCount())
}

// Exact-fit allocations leave room for subsequent frames only inside the binding limit.
// A request beyond it fails before replacing either buffer.
#test
{
    const Limit = 4096_u64
    var device: RecordingDevice
    device.featureSet.maxStorageBufferBytes = Limit * #sizeof(u32)
    let gpu: IDevice = ref device
    var buffers: Array!{GpuCullBuffer}
    defer buffers[0].release(gpu)

    discard expect GpuCullBuffer.reserve(gpu, ref buffers, 0, 10, 1000)
    Swag.require(buffers[0].inputCapacity == 1024 and buffers[0].outputCapacity == 1500)
    discard expect GpuCullBuffer.reserve(gpu, ref buffers, 0, Limit - 8, 1000)
    Swag.require(buffers[0].inputCapacity == Limit)

    let input    = buffers[0].input
    let output   = buffers[0].output
    let created  = device.bufferDescs.count
    requireError(try GpuCullBuffer.reserve(gpu, ref buffers, 0, 10, Limit + 1), Errors.OverflowError)
    Swag.require(buffers[0].input == input and buffers[0].output == output)
    requireError(try GpuCullBuffer.reserve(gpu, ref buffers, 0, Limit + 1, 2000), Errors.OverflowError)
    Swag.require(device.bufferDescs.count == created)
}

// A cut and its instance-culling tail keep the current allocations if their
// mandatory words do not fit. Huge tail requests must fail before addition.
#test
{
    const Limit = 1024_u64
    var device: RecordingDevice
    device.featureSet.maxStorageBufferBytes = Limit * #sizeof(u32)
    let gpu: IDevice = ref device
    var cut: GpuClusterCut
    defer cut.release(gpu)
    var tables: ClusterCutTables
    defer tables.release(gpu)
    var buckets: [1] ClusterCutBucket = [{draws: {capacity: 1}}]
    expect cut.prepare(gpu, ref tables, 0, [], buckets)
    let used    = cut.frames[0].used
    let output  = cut.output()
    let created = device.bufferDescs.count

    Swag.require(expect cut.reserveTail(gpu, Limit - used) == used)
    requireError(try cut.reserveTail(gpu, Limit + 1 - used), Errors.OverflowError)
    requireError(try cut.reserveTail(gpu, Swag.U64.Max), Errors.OverflowError)
    Swag.require(cut.output() == output and cut.frames[0].used == used)

    buckets[0].capacity = 300
    requireError(try cut.prepare(gpu, ref tables, 0, [], buckets), Errors.OverflowError)
    Swag.require(device.bufferDescs.count == created)
    Swag.require(cut.output() == output and cut.frames[0].used == used)

    var phases: [2] ClusterCutBucket = [{draws: {capacity: 1}}, {draws: {capacity: 1}}]
    let occlusion = ClusterOcclusion{occludes: true, buckets: 1}
    let seeding = ClusterSeeding{slots: Swag.U64.Max, slotWords: 2}
    expect cut.prepare(gpu, ref tables, 0, [], phases, occlusion, seeding)
    Swag.require(cut.constants.occlusion == 0 and not cut.visibility.isValid())
    Swag.require(cut.output() == output and device.bufferDescs.count == created)
}

// The instance pass can retest classic levels without retaining a full cluster history.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var cut: GpuClusterCut
    defer cut.release(gpu)
    var tables: ClusterCutTables
    defer tables.release(gpu)
    var phases: [2] ClusterCutBucket = [{draws: {capacity: 2}, instanced: true}, {draws: {capacity: 2}, instanced: true}]
    Swag.require(phases[0].entryWords() == 2)
    phases[0].cameraInstances = true
    phases[1].cameraInstances = true
    Swag.require(phases[0].entryWords() == 1)
    let occlusion = ClusterOcclusion{occludes: true, lateClassic: true, buckets: 1, width: 64, height: 64}
    let primitives: [1] Shading.CutPrimitive = [{}]
    let seeding = ClusterSeeding{primitives: primitives, slots: 2, slotWords: 120, visibilityLimit: 160, tests: 250}
    expect cut.prepare(gpu, ref tables, 0, [], phases, occlusion, seeding)
    Swag.require(cut.constants.occlusion != 0 and not cut.hides and not cut.constants.testCapacity)
    let frame = cast(*const Shading.CutFrame, cut.frames[0].viewData.buffer + cut.constants.frameTable)
    Swag.require(frame.seedSlot == 0 and frame.lateClassic == 1)
    Swag.require(phases[0].commands != phases[1].commands and phases[0].slots != phases[1].slots)
    Swag.require(cut.visibilityCapacity <= seeding.visibilityLimit)
}

// A slot may keep the first primitive but lack room for the second one's group bits.
#test
{
    Swag.require(GpuClusterCut.keepsHistory(0, 32, 32, 5))
    Swag.require(GpuClusterCut.keepsHistory(5, 33, 32, 11))
    Swag.require(not GpuClusterCut.keepsHistory(5, 33, 33, 11))
    Swag.require(not GpuClusterCut.keepsHistory(Swag.U32.Max, 1, 1, Swag.U32.Max))
}

// The chunk counts used by the camera follow page publication, relocation and retirement.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var tables: ClusterCutTables
    defer tables.release(gpu)
    var dag: MeshClusterDag
    dag.groups.add({childCount: 3})
    dag.clusters.add([{source: MeshPageCook.NoGroup, indexCount: 3, resident: true, place: {chunk: 0}},
                      {source: MeshPageCook.NoGroup, indexCount: 3, resident: true, place: {chunk: 2}},
                      {source: MeshPageCook.NoGroup, indexCount: 3, resident: false, place: {chunk: 2}}])
    let dags: [2] *const MeshClusterDag = [ref dag, ref dag]
    expect tables.build(gpu, dags)
    var placements: Array!{ClusterPlacement}
    tables.setPageResidency(0, ref dag, ref placements)
    tables.setPageResidency(1, ref dag, ref placements)
    Swag.require(tables.chunkPages[0].toSlice() == [1_u32, 0, 1])

    dag.clusters[0].place.chunk = 1
    dag.clusters[1].resident    = false
    dag.clusters[2].resident    = true
    tables.setPageResidency(0, ref dag, ref placements)
    Swag.require(tables.chunkPages[0].toSlice() == [0_u32, 1, 1])
    Swag.require(tables.chunkPages[1].toSlice() == [1_u32, 0, 1])

    dag.clusters[2].resident = false
    tables.setPageResidency(0, ref dag, ref placements)
    Swag.require(tables.chunkPages[0].toSlice() == [0_u32, 1])
}

// A decision between the clusters and the classic level of a draw belongs to its instance, and leaves once nothing asks for it.
#test
{
    var world: RenderWorld
    var scene = screenCube()
    world.extract(ref scene)
    var held = world.add(0, Matrix4x4.createIdentity())
    let item = DrawItem{instance: held.slot, primitive: 3}
    var gates: ClusterGates

    func entryOf(world: *const RenderWorld, item: DrawItem, view: u64)->ClusterGateEntry
        =>
    {{item.id(), view}, 100, item.instance, world.generations[item.instance]}

    let early = entryOf(ref world, item, 0)
    Swag.require(gates.draws(ref world, item, 0))
    gates.keep(ref world, early, false)
    Swag.require(not gates.draws(ref world, item, 0) and gates.draws(ref world, item, 1))

    // The next instance of the slot decides for itself, whatever the frame in flight measured.
    world.remove(held)
    held = world.add(0, Matrix4x4.createIdentity())
    Swag.require(held.slot == item.instance)
    Swag.require(gates.draws(ref world, item, 0))
    gates.keep(ref world, early, false)
    Swag.require(gates.draws(ref world, item, 0))
    gates.keep(ref world, entryOf(ref world, item, 0), false)
    Swag.require(not gates.draws(ref world, item, 0))

    // Views that come and go do not add up, and the draw still in use keeps its decision.
    for frame in 20000
    {
        gates.keep(ref world, entryOf(ref world, item, frame + 1), true)
        gates.endFeedback()
        Swag.require(not gates.draws(ref world, item, 0))
    }

    Swag.require(gates.items.count < 4 * ClusterGates.MaxAge)
}

// A small descriptor may fit camera culling but fail to hold the same buckets
// replicated for every redrawn shadow view.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    let representative = scene.meshes[0].primitives[0]
    for _ in 23
    {
        scene.meshes[0].primitives.add(representative)
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.retainShadowAtlas = false
    var world: RenderWorld
    prepareShadowCulling(ref renderer, ref world, ref scene)
    discard addGrid(ref world, 0, 0, 2048)
    var camera: OrbitCamera
    camera.fit(world.bounds())
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {})

    let culling = ref renderer.viewState.shadowCulling
    Swag.require(culling.active and culling.buckets.count == 24)
    let views = culling.pass.constants.viewCount
    Swag.require(views >= 2)
    let requested = cast(u64, culling.lists) + cast(u64, views) * culling.entries + renderer.drawTable().tree.scratchWords(views)
    let bytes = requested * #sizeof(u32)
    Console.printf("shadow budget: % views, % words per view, % bytes required\n", views, culling.entries, bytes)

    device.featureSet.maxStorageBufferBytes = bytes
    expect renderer.render(ref world, camera, target, {})
    Swag.require(culling.active and livePasses(ref renderer, "shadow culling") == 1, "an exact-fit list should stay on the GPU")

    device.featureSet.maxStorageBufferBytes = bytes - #sizeof(u32)
    let first = device.submissions.count
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not culling.active and livePasses(ref renderer, "shadow culling") == 0,
                 "oversized shadow lists were selected after the binding limit was known")
    let cpu = shadowDraws(ref device, first)
    Swag.require(cpu.direct > 0 and cpu.indirect == 0 and livePasses(ref renderer, "instance culling") == 1)

    device.featureSet.maxStorageBufferBytes = bytes
    expect renderer.render(ref world, camera, target, {})
    Swag.require(culling.active and livePasses(ref renderer, "shadow culling") == 1)
}
