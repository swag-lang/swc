#global private

using Core, Core.Math

// Draws the next frame of `worlds` as the thread of `view` does, and returns its image and the
// world it drew.
func drawNextWorld(renderer: *Renderer, worlds: *ViewWorlds, view: *View, scene: maybe *const Scene, mirrored: bool, request: RenderView)->struct {image: Pixel.Image, world: *const RenderWorld}
{
    var work       = ViewSceneWork{scene: scene}
    let world      = worlds.nextWorld(renderer, mirrored, ref work)
    let extracting = ref work
    let prepare    = func|worlds, view, renderer, mirrored, extracting|(_: Threading.TaskJob) fail
    {
        extracting.extract(worlds, renderer.profiler())
        worlds.prepare(view, renderer, mirrored)
    }

    expect renderer.renderPrepared(world, prepare, request)
    return {expect Prism.readTarget(renderer.device, request.target), world}
}

// Every frame of a scene without anything to pose draws the extracted world itself. The view
// keeps no copy of its instances, and draws what it draws of the same world relayed.
#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    let scene = screenCube()
    expect rig.renderer.upload(ref scene)
    let target = expect rig.gpu.createTarget({width: 64, height: 64})
    defer rig.gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let request = RenderView{camera: camera, target: target, settings: rig.renderer.settings}

    var handoff: WorldHandoff
    var view:    View
    var worlds:  ViewWorlds
    let first = drawNextWorld(rig.renderer, ref worlds, ref view, ref scene, false, request)
    Swag.require(first.world == ref worlds.extracted and
                 worlds.extracted.still and
                 worlds.extracted.instanceCount() != 0)
    Swag.require(first.world.changeRing.isEmpty())
    for _ in 3
    {
        let next = drawNextWorld(rig.renderer, ref worlds, ref view, null, false, request)
        Swag.require(next.world == first.world)
        Swag.require(countDifferent(first.image, next.image) == 0, "a still world changed between two frames")
    }

    for ref slot in worlds.slots
    {
        Swag.require(not slot.relayed and slot.world.transforms.capacity == 0)
    }

    for ref table in rig.renderer.drawTables
    {
        Swag.require(table.records.capacity == 0, "the uploaded records of a still world were kept")
    }

    Swag.require(rig.renderer.temporal.previousTransforms.capacity == 0 and rig.renderer.temporal.sparseTransforms.isEmpty())
    Swag.require(not rig.renderer.previousTransforms.buffer.buffer.isValid())

    // An attached hand-off relays its world, with the snapshots an editable one needs.
    var source: RenderWorld
    source.extract(ref scene)
    Swag.require(not source.still)
    view.attachWorld(ref handoff)
    Swag.require(handoff.publish(ref source))
    let relayed = drawNextWorld(rig.renderer, ref worlds, ref view, null, true, request)
    Swag.require(relayed.world != ref worlds.extracted and worlds.slots[worlds.slot].relayed)
    Swag.require(countDifferent(first.image, relayed.image) == 0, "a still world draws apart from its relayed copy")
    source.setTransform(source.instanceOf(0), Matrix4x4.createTranslation({0.5, 0, 0}))
    Swag.require(handoff.publish(ref source))
    let moved = drawNextWorld(rig.renderer, ref worlds, ref view, null, true, request)
    Swag.require(countDifferent(first.image, moved.image) != 0, "a relayed instance did not move")

    // Back on the scene, the slots hold nothing again.
    let back = drawNextWorld(rig.renderer, ref worlds, ref view, null, false, request)
    Swag.require(back.world == ref worlds.extracted)
    Swag.require(countDifferent(first.image, back.image) == 0)
    for ref slot in worlds.slots
    {
        Swag.require(not slot.relayed and slot.world.transforms.capacity == 0)
    }
}

// The view reuses its distance-block decision in the world job, and still updates on a crossing.
#test
{
    var device: RecordingDevice
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    let node = ref scene.nodes[0]
    node.instanceEndDistance = 5
    for _ in InstanceTree.Fanout
    {
        node.instances.add(Transform3.Identity)
        node.instances.add(Transform3{{50, 0, 0}, Quaternion.Identity, Vector3.One})
    }

    var worlds: ViewWorlds
    worlds.extracted.extractCameraScene(ref scene, {2, 0, 0}, false)
    worlds.still = true
    expect renderer.upload(ref scene)
    let gpu: IDevice = ref device
    let target = expect gpu.createTarget({width: 8, height: 8})
    renderer.deviceThread = ref executor
    defer
    {
        renderer.finishFrames()
        renderer.deviceThread = null
        gpu.destroyTarget(target)
    }
    let complete = func||(failure: maybe any) { Swag.require(not failure) }
    expect renderer.renderPrepared(ref worlds.extracted, func||(_: Threading.TaskJob) fail {},
                                   {camera: OrbitCamera{distance: 4, sceneRadius: 2}, target: target, settings: renderer.settings}, complete)
    Swag.require(renderer.hasFrameInFlight())
    var work = ViewSceneWork{cameraScene: ref scene, eye: {3, 0, 0}}
    discard worlds.nextWorld(ref renderer, false, ref work)
    Swag.require(work.distanceChecked and not work.distanceNeeded and renderer.hasFrameInFlight())
    work.extract(ref worlds, renderer.profiler())
    Swag.require(not work.distanceChecked and worlds.extracted.still)

    work.eye = {50, 0, 0}
    discard worlds.nextWorld(ref renderer, false, ref work)
    Swag.require(work.distanceChecked and work.distanceNeeded and not renderer.hasFrameInFlight())
    work.extract(ref worlds, renderer.profiler())
    for handle, index in worlds.extracted.instancesOf(0)
    {
        Swag.require(worlds.extracted.contains(handle) == (index % 2 == 1))
    }
}

// A scene with clips is relayed, and replacing it with a still one releases the relays.
#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    let still = screenCube()
    var posed = screenCube()
    posed.animations.add({})
    expect rig.renderer.upload(ref still)
    let target = expect rig.gpu.createTarget({width: 32, height: 32})
    defer rig.gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(still.bounds())
    let request = RenderView{camera: camera, target: target, settings: rig.renderer.settings}

    var view:   View
    var worlds: ViewWorlds
    let animated = drawNextWorld(rig.renderer, ref worlds, ref view, ref posed, false, request)
    Swag.require(animated.world == ref worlds.slots[worlds.slot].world and not worlds.extracted.still)
    let next = drawNextWorld(rig.renderer, ref worlds, ref view, null, false, request)
    Swag.require(next.world == ref worlds.slots[worlds.slot].world and next.world != animated.world)

    let replaced = drawNextWorld(rig.renderer, ref worlds, ref view, ref still, false, request)
    Swag.require(replaced.world == ref worlds.extracted and worlds.extracted.still)
    Swag.require(worlds.slots[0].world.transforms.capacity == 0 and worlds.slots[1].world.transforms.capacity == 0)
    Swag.require(countDifferent(animated.image, replaced.image) == 0)

    let again = drawNextWorld(rig.renderer, ref worlds, ref view, ref posed, false, request)
    Swag.require(again.world == ref worlds.slots[worlds.slot].world and not worlds.extracted.still)
    Swag.require(countDifferent(animated.image, again.image) == 0)
}

// Picking turns the culling copy of the draw table on and off without writing the records of a
// still world again.
#test
{
    let scene = screenCube()
    var world: RenderWorld
    world.extractStill(ref scene)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var table:  DrawTable
    defer table.release(gpu)
    expect table.upload(gpu, ref world, culling: false)
    let buffer = table.buffer.buffer
    Swag.require(table.records.capacity == 0 and buffer.isValid())
    for culling in [true, false, true]
    {
        expect table.upload(gpu, ref world, culling: culling)
        Swag.require(table.buffer.buffer == buffer and table.records.capacity == 0)
        Swag.require(table.cullCurrent == culling and (not culling or table.cullRecords.count == world.slotCount()))
    }

    // Another world replaces every record.
    var other: RenderWorld
    other.extract(ref scene)
    expect table.upload(gpu, ref other, culling: true)
    Swag.require(table.records.count == other.slotCount())
}

// An extraction leaves no room in the arrays of its instances.
#test
{
    var scene = screenCube()
    for index in 100
    {
        scene.nodes.add(Node{mesh: 0, translation: {cast(f32, index), 0, 0}})
        scene.roots.add(cast(u32, scene.nodes.count - 1))
    }

    var world: RenderWorld
    world.extractStill(ref scene)
    Swag.require(world.slotCount() == 101 and world.transforms.capacity == 101 and world.boxes.capacity == 101)
}

// A still world larger than one upload chunk writes every record in its place, and keeps no mirror.
#test
{
    var scene = screenCube()
    for index in 70000
    {
        scene.nodes.add(Node{mesh: 0, translation: {cast(f32, index), 0, 0}})
        scene.roots.add(cast(u32, scene.nodes.count - 1))
    }

    var world: RenderWorld
    world.extractStill(ref scene)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var table:  DrawTable
    defer table.release(gpu)
    expect table.upload(gpu, ref world)
    Swag.require(table.records.capacity == 0 and table.buffer.buffer.isValid())

    var expected: Array!{Shading.DrawConstants}
    expected.resize(world.slotCount())
    for slot in world.slotCount()
    {
        discard expected[slot].refresh(ref world, slot, uploaded: false)
    }

    let contents = unwrap device.contents[table.buffer.buffer.id - 1].buffer
    Swag.require(Memory.compare(contents, unwrap expected.buffer, expected.count * #sizeof(Shading.DrawConstants)) == 0)
}
