#global private

using Core, Core.Math, Gpu.Vulkan

// Returns a scene placing one triangle on each of `count` root nodes along X.
func rowScene(count: u32)->Scene
{
    var result:    #returntype
    var primitive: Primitive
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices:   [3] u32     = [0, 1, 2]
    primitive.positions.add(corners)
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    for index in count
    {
        result.nodes.add(Node{mesh: 0, translation: {cast(f32, index), 0, 0}})
        result.roots.add(index)
    }

    return result
}

// Requires that `mirror` draws what `source` holds: the same slots, live instances and
// transforms, and the same lights.
func requireMirror(mirror, source: *const RenderWorld)
{
    Swag.require(mirror.slotCount() == source.slotCount() and mirror.instanceCount() == source.instanceCount())
    for slot in source.slotCount()
    {
        Swag.require(mirror.meshes[slot] == source.meshes[slot])
        if source.meshes[slot] != NoMesh
        {
            Swag.require(mirror.generations[slot] == source.generations[slot])
            requireMatrix(mirror.transforms[slot], source.transforms[slot], 0)
            requireVector(mirror.boxes[slot].center, source.boxes[slot].center)
        }
    }

    Swag.require(mirror.lightCount() == source.lightCount())
}

// The first hand-off carries the whole world; later ones carry the changed slots only, and the
// mirror's own change log names them, so its renderer writes those records alone.
#test
{
    var scene = rowScene(64)
    var source, mirror: RenderWorld
    source.extract(ref scene)
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1)
    requireMirror(ref mirror, ref source)
    Swag.require(handoff.receive(ref mirror) == 0)

    let cursor = mirror.changeCursor()
    let moved  = source.instanceOf(5)
    source.setTransform(moved, Matrix4x4.createTranslation({0, 7, 0}))
    let light = source.addLight(Light{}, Matrix4x4.createIdentity())
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1)
    requireMirror(ref mirror, ref source)
    var slots: Array!{u32}
    Swag.require(mirror.changedSlots(cursor, ref slots) and slots.count == 1 and slots[0] == moved.slot)

    // Nothing changed: nothing is handed over.
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 0)

    // The writer retries when the reader frees a packet.
    source.setTransform(moved, Matrix4x4.createTranslation({0, 8, 0}))
    Swag.require(handoff.publish(ref source))
    source.remove(source.instanceOf(63))
    source.remove(source.instanceOf(62))
    Swag.require(handoff.publish(ref source))
    source.setLightTransform(light, Matrix4x4.createTranslation({1, 0, 0}))
    let added = source.add(0, Matrix4x4.createTranslation({0, 0, 9}))
    Swag.require(not handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 2)
    Swag.require(mirror.slotCount() == 62)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1)
    requireMirror(ref mirror, ref source)
    requireVector(mirror.lightPosition(light), {1, 0, 0})
    Swag.require(mirror.contains(added) and mirror.contains(moved))

    // One delta grows the mirror and leaves a hole before the last appended slot.
    let growthCursor = mirror.changeCursor()
    let retired      = source.add(0, Matrix4x4.createTranslation({0, 0, 3}))
    let far          = source.add(0, Matrix4x4.createTranslation({0, 0, 4}))
    source.remove(retired)
    source.setTransform(far, Matrix4x4.createTranslation({0, 0, 5}))
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(not mirror.contains(retired) and mirror.contains(far))
    slots.clear()
    Swag.require(mirror.changedSlots(growthCursor, ref slots) and slots.toSlice() == [retired.slot, far.slot, retired.slot, far.slot])
    requireMirror(ref mirror, ref source)

    // A cleared and extracted source goes whole again.
    source.extract(ref scene)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1)
    requireMirror(ref mirror, ref source)
}

// An empty world releases old slot storage only after the reader retires the packets using it.
#test
{
    let scene = rowScene(1)
    var source, mirror: RenderWorld
    source.extract(ref scene)
    let instance = source.instanceOf(0)
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)

    for ref packet in handoff.packets
    {
        packet.records.reserve(256)
        packet.deformation.reserve(256)
    }
    discard handoff.captured.add(0)
    handoff.captureMasks.resize(256)
    handoff.captureOrder.resize(256)
    source.setTransform(instance, Matrix4x4.createTranslation({0, 7, 0}))
    let pending = handoff.writer
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.packets[pending].records.count == 1)

    source.clear()
    Swag.require(handoff.publish(ref source))
    Swag.require(not handoff.emptyTrimmed and handoff.packets[pending].records.count == 1 and
                 handoff.packets[pending].records.capacity >= 256 and handoff.packets[pending].deformation.capacity >= 256)
    Swag.require(handoff.captured.capacity == 0 and handoff.captureMasks.capacity == 0 and handoff.captureOrder.capacity == 0)
    Swag.require(handoff.receive(ref mirror) == 2 and mirror.slotCount() == 0)

    // Even an unchanged-world publication retries the packets that were still in flight.
    Swag.require(handoff.publish(ref source) and handoff.emptyTrimmed)
    for ref packet in handoff.packets
    {
        Swag.require(packet.records.capacity == 0 and packet.deformation.capacity == 0)
    }

    source.extract(ref scene)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    requireMirror(ref mirror, ref source)
}

// Catalog-only packets leave the placement journal valid. A placement may use the new
// catalog in the same packet, including when a third mount waits for a free packet.
#test
{
    const Placed = 16_384
    let scene = rowScene(Placed)
    var region = rowScene(0)
    region.meshes[0].primitives[0].positions[2] = {0, 7, 0}
    var source, mirror: RenderWorld
    source.extract(ref scene)
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    let beginning = source.changeCursor()

    let first = handoff.writer
    source.appendMeshCatalog(ref region)
    Swag.require(handoff.publish(ref source))
    let packet = ref handoff.packets[first]
    Swag.require(not packet.full and packet.records.isEmpty() and packet.log.isEmpty(),
                 Format.toString("one new mesh copied % existing placement slots", packet.world.slotCount()))
    Swag.require(source.changeCursor().origin == beginning.origin and source.changeCursor().serial == beginning.serial)

    var morph: MorphTarget
    morph.positions.add([{0, 0, 0}, {0, 0, 0}, {0, 2, 0}])
    region.meshes[0].primitives[0].targets.add(#move morph)
    let second = handoff.writer
    source.appendMeshCatalog(ref region)
    let a = source.add(2, Matrix4x4.createTranslation({0, 0, 3}))
    Swag.require(handoff.publish(ref source))
    Swag.require(not handoff.packets[second].full and handoff.packets[second].records.count == 1)

    source.appendMeshCatalog(ref region)
    let b = source.add(3, Matrix4x4.createTranslation({0, 0, 4}))
    Swag.require(not handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 2)
    Swag.require(mirror.meshFirst.toSlice() == [0, 1, 2, 3] and mirror.contains(a) and not mirror.contains(b))
    requireVector(mirror.primitiveBoxes[2].extent, source.primitiveBoxes[2].extent)

    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(mirror.meshFirst.toSlice() == [0, 1, 2, 3, 4] and mirror.contains(a) and mirror.contains(b))
    Swag.require(mirror.targetFirst.toSlice() == [0, 0, 0, 1, 2] and mirror.targetBoxes.count == 2)
    Swag.require(Memory.bytesEqual(ref mirror.targetBoxes[1], ref source.targetBoxes[1]))
    var changed: Array!{u32}
    Swag.require(mirror.changedSlots(beginning, ref changed) and changed.toSlice() == [a.slot, b.slot])
    requireMirror(ref mirror, ref source)

    source.clear()
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    source.appendMeshCatalog(ref region)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(mirror.meshFirst.toSlice() == [0, 1] and mirror.targetFirst.toSlice() == [0, 1])
}

// Uploads the append in place while the draw and cull records for a static world remain current.
// Replacing existing mesh bounds must take the full catalog path even without a placement edit.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var table: DrawTable
    defer table.release(gpu)
    var scene = rowScene(4096)
    let mesh = scene.meshes[0]
    for _ in 15
    {
        scene.meshes.add(mesh)
    }

    var source, mirror: RenderWorld
    source.extract(ref scene)
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    expect table.upload(gpu, ref mirror, true)
    let boxBuffer = table.primitiveBoxes.buffer
    let meshBuffer = table.meshPrimitives.buffer
    let cullRevision = table.cullRevision
    device.bufferWrites.clear()

    var region = rowScene(0)
    region.meshes[0].primitives[0].positions[2] = {0, 10, 0}
    source.appendMeshCatalog(ref region)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    expect table.upload(gpu, ref mirror, true)
    Swag.require(table.cullRevision == cullRevision and table.cullRecords.count == 4096)
    Swag.require(table.primitiveBoxes.buffer == boxBuffer and table.meshPrimitives.buffer == meshBuffer)
    Swag.require(device.bufferWrites.count == 2)
    Swag.require(device.bufferWrites[0].buffer == boxBuffer.id and device.bufferWrites[0].offset == 16 * 2 * #sizeof(Vector4) and device.bufferWrites[0].size == 2 * #sizeof(Vector4))
    Swag.require(device.bufferWrites[1].buffer == meshBuffer.id and device.bufferWrites[1].offset == 16 * #sizeof(u32) and device.bufferWrites[1].size == #sizeof(Vector4))
    let words: [4] u32 = [16, 17, 0, 0]
    let meshBytes = device.contents[meshBuffer.id - 1].toSlice()
    Swag.require(Memory.compare(ref meshBytes[16 * #sizeof(u32)], ref words[0], #sizeof(#typeof(words))) == 0)
    let extent = Vector4{0.5, 5, 0, 0}
    let boxBytes = device.contents[boxBuffer.id - 1].toSlice()
    Swag.require(Memory.compare(ref boxBytes[33 * #sizeof(Vector4)], ref extent, #sizeof(Vector4)) == 0)

    source.primitiveBoxes[0].extent.y = 3
    source.restartChanges()
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    expect table.upload(gpu, ref mirror, true)
    let replaced = Vector4{0.5, 3, 0, 0}
    let bytes = device.contents[boxBuffer.id - 1].toSlice()
    Swag.require(Memory.compare(ref bytes[#sizeof(Vector4)], ref replaced, #sizeof(Vector4)) == 0)
}

struct FinalPublication
{
    deliver: func||()->WorldDelivery
    outcome: WorldDelivery
    done:    u32
}

func deliverWorld(thread: *const Threading.Thread)
{
    let run = expect cast(*FinalPublication, thread.userParam)
    run.outcome = run.deliver()
    Swag.atomicStore(ref run.done, 1)
}

func waitForWorldPacket(handoff: *WorldHandoff, ready: u32, serial: u64)
{
    Threading.waitUntil("the final packet is published", func|handoff, ready, serial|()->bool
    {
        for index in 3_u32 where Swag.atomicLoad(ref handoff.states[index]) == ready
        {
            if handoff.packets[index].serial == serial
            {
                return true
            }
        }

        return false
    })
}

// A replacement reader needs a full baseline before it can apply changes from the source.
#test
{
    let scene = rowScene(2)
    var source, mirror, replacement: RenderWorld
    var handoff: WorldHandoff
    var initial: WorldFrameSnapshot
    Swag.require(handoff.publishFrame(ref source, [], 0))
    Swag.require(handoff.receiveFrame(ref mirror, ref initial) == 1 and initial.hasFrame())

    source.extract(ref scene)
    replacement.extract(ref scene)
    let original = source.referenceOf(source.instanceOf(0))
    let local = replacement.referenceOf(replacement.instanceOf(0))
    source.setTransform(source.instanceOf(0), Matrix4x4.createTranslation({4, 0, 0}))
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)

    source.setTransform(source.instanceOf(1), Matrix4x4.createTranslation({7, 0, 0}))
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref replacement) == 0)
    Swag.require(replacement.resolveInstance(local).isValid())
    Swag.require(not replacement.resolveInstance(original).isValid())

    Swag.require(handoff.publish(ref source) and handoff.receive(ref replacement) == 1)
    requireMirror(ref replacement, ref source)
    Swag.require(replacement.resolveInstance(original) == source.instanceOf(0))
    Swag.require(not replacement.resolveInstance(local).isValid())

    // Returning to the earlier mirror also needs a snapshot when no changes are queued.
    Swag.require(handoff.receive(ref mirror) == 0)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    requireMirror(ref mirror, ref source)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 0)
}

// A slow minimap receives a replacement mirror before it records or presents the final tick.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let scene           = rowScene(2)
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 24, height: 24, sampled: true})
    defer gpu.destroyTarget(target)
    let view = renderer.createView()

    var source, mirror, replacement: RenderWorld
    source.extract(ref scene)
    var handoff: WorldHandoff
    var frame:   WorldFrameSnapshot
    let first = handoff.writer
    Swag.require(handoff.publishFrame(ref source, [], 0))
    let ready = Swag.atomicLoad(ref handoff.states[first])
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 1)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var views: [1] RenderView = [{view: view, target: target, camera: camera,
                                  settings: {neutralLighting: true, samples: 1}}]
    Swag.require(handoff.publishFrame(ref source, views, 1, originRevision: 40))
    Swag.require(handoff.publishFrame(ref source, views, 2, originRevision: 40))

    source.setTransform(source.instanceOf(1), Matrix4x4.createTranslation({5, 0, 0}))
    views[0].camera.distance = 5
    var run = FinalPublication{deliver: func|ref handoff, ref source, ref views|()->WorldDelivery
                               => handoff.deliverFrame(ref source, views, 5, originRevision: 41)}
    var writer: Threading.Thread
    expect writer.init(ref deliverWorld, ref run)
    expect writer.start()
    defer
    {
        if writer.isValid()
        {
            handoff.cancelDelivery()
            writer.wait()
        }
    }

    Threading.waitUntil("the final minimap tick waits behind the queued updates",
                        func|ref handoff|()->bool => Swag.atomicLoad(ref handoff.deliveryWaiting) != 0)
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 2 and frame.simulationTick() == 2)
    waitForWorldPacket(ref handoff, ready, 3)
    Swag.require(handoff.receiveFrame(ref replacement, ref frame) == 0)
    Swag.require(not replacement.instanceCount() and frame.simulationTick() == 2 and frame.originRevision() == 40)
    waitForWorldPacket(ref handoff, ready, 4)
    Swag.require(Swag.atomicLoad(ref run.done) == 0)

    let previousSubmissions = device.batches.count
    Swag.require(handoff.receiveFrame(ref replacement, ref frame) == 1)
    Swag.require(expect writer.waitFor(5_s))
    Swag.require(run.outcome == .Received and
                 frame.simulationTick() == 5 and
                 frame.originRevision() == 41 and
                 frame.views()[0].camera.distance == 5)
    Swag.require(device.batches.count == previousSubmissions)
    requireMirror(ref replacement, ref source)

    var exchange: ViewTargetExchange
    let graphics = cast(u32, QueueKind.Graphics)
    let previousCompletion = device.queueDone[graphics]
    let lease    = exchange.reserve(previousCompletion)
    device.holdQueues = true
    var reports: [1] ViewSubmission
    expect renderer.renderViews(ref replacement, frame.views(), reports)
    Swag.require(reports[0].status == .Submitted and not (expect reports[0].pollReady(gpu)))
    Swag.require(reports[0].simulationTick.known and reports[0].simulationTick.value == 5)

    var finish: CommandList
    finish.barrier(Barrier.ofTarget(target, .Color, .ColorTarget, .ShaderRead))
    let available = expect gpu.submit({lists: [ref finish]})
    Swag.require(available.value > reports[0].tickets[graphics].value)
    Swag.require(exchange.publish(lease, target, available, reports[0].serial))
    Swag.require(not exchange.take(previousCompletion).lease.isValid())

    device.completeAll()
    Swag.require(expect reports[0].pollReady(gpu))
    let completion = device.queueDone[graphics]
    let presented  = exchange.take(completion)
    Swag.require(presented.lease == lease and
                 presented.serial == reports[0].serial and
                 presented.ready == available)
    let state = unwrap renderer.stateOf(view)
    state.frameProfiler.collect(gpu)
    let profile = unwrap renderer.frameStats(view)
    Swag.require(profile.submissionSerial == presented.serial and profile.simulationTick.known and profile.simulationTick.value == 5)
    Swag.require(profile.tickets[graphics] == reports[0].tickets[graphics] and profile.tickets[graphics] != available)
    Swag.require(exchange.release(presented.lease) and exchange.isDrained(completion))
    Swag.require(not exchange.take(completion).lease.isValid())
}

// The producer can stop after its final removal while both packets are occupied. The wait
// returns only after the removal is applied, or when the view detaches.
#test
{
    let scene = rowScene(1)
    for detach in [false, true]
    {
        var source, mirror: RenderWorld
        source.extract(ref scene)
        let instance = source.instanceOf(0)
        var handoff: WorldHandoff
        var view: View
        view.attachWorld(ref handoff)
        let first = handoff.writer
        Swag.require(handoff.publish(ref source))
        let ready = Swag.atomicLoad(ref handoff.states[first])
        source.setTransform(instance, Matrix4x4.createTranslation({1, 0, 0}))
        Swag.require(handoff.publish(ref source))
        source.remove(instance)
        Swag.require(not handoff.publish(ref source))

        var run = FinalPublication{deliver: func|ref handoff, ref source|()->WorldDelivery => handoff.deliver(ref source)}
        var writer: Threading.Thread
        expect writer.init(ref deliverWorld, ref run)
        expect writer.start()
        Threading.waitUntil("the final publication waits for the reader",
                            func|ref handoff|()->bool => Swag.atomicLoad(ref handoff.deliveryWaiting) != 0)
        Swag.require(Swag.atomicLoad(ref run.done) == 0)
        if detach
        {
            view.detachWorld()
            Swag.require(expect writer.waitFor(5_s))
            Swag.require(run.outcome == .Cancelled and handoff.published == 2)
            Swag.require(handoff.deliver(ref source) == .Cancelled)
            continue
        }

        Swag.require(handoff.receive(ref mirror) == 2 and mirror.contains(instance))
        waitForWorldPacket(ref handoff, ready, 2)
        Swag.require(Swag.atomicLoad(ref run.done) == 0)
        Swag.require(handoff.receive(ref mirror) == 1 and not mirror.contains(instance))
        Swag.require(expect writer.waitFor(5_s))
        Swag.require(run.outcome == .Received)
        view.detachWorld()
    }
}

enum FinalFrameCancellation
{
    None
    BeforePublication
    AfterPublication
}

// Pausing under back pressure keeps the final view inputs paired with the world at their tick.
#test
{
    let scene = rowScene(1)
    for cancel in [FinalFrameCancellation.None, .BeforePublication, .AfterPublication]
    {
        var source, mirror: RenderWorld
        var handoff:        WorldHandoff
        var frame:          WorldFrameSnapshot
        source.extract(ref scene)
        let instance = source.instanceOf(0)
        var views: [1] RenderView = [{camera: {distance: 1}}]
        let first    = handoff.writer
        Swag.require(handoff.publishFrame(ref source, views, 1, originRevision: 20))
        let ready = Swag.atomicLoad(ref handoff.states[first])
        views[0].camera.distance = 2
        Swag.require(handoff.publishFrame(ref source, views, 2, originRevision: 21))
        source.setTransform(instance, Matrix4x4.createTranslation({3, 0, 0}))
        views[0].camera.distance = 3

        var run = FinalPublication{deliver: func|ref handoff, ref source, ref views|()->WorldDelivery
                                   => handoff.deliverFrame(ref source, views, 3, originRevision: 22)}
        var writer: Threading.Thread
        expect writer.init(ref deliverWorld, ref run)
        expect writer.start()
        defer
        {
            if writer.isValid()
            {
                handoff.cancelDelivery()
                writer.wait()
            }
        }

        Threading.waitUntil("the final frame waits for the reader",
                            func|ref handoff|()->bool => Swag.atomicLoad(ref handoff.deliveryWaiting) != 0)
        if cancel == .BeforePublication
        {
            handoff.cancelDelivery()
            Swag.require(expect writer.waitFor(5_s))
            Swag.require(run.outcome == .Cancelled and handoff.published == 2)
        }

        Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 2)
        Swag.require(frame.simulationTick() == 2 and frame.views()[0].camera.distance == 2)
        Swag.require(frame.originRevision() == 21 and mirror.originRevision == 21)
        Swag.require(mirror.transforms[instance.slot].m[3, 0] == 0)
        if cancel == .BeforePublication
        {
            Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 0)
            Swag.require(frame.simulationTick() == 2 and frame.originRevision() == 21)
            handoff.resumeDelivery()
            run.done = 0
            expect writer.init(ref deliverWorld, ref run)
            expect writer.start()
        }

        waitForWorldPacket(ref handoff, ready, 2)
        Swag.require(Swag.atomicLoad(ref run.done) == 0)
        if cancel == .AfterPublication
        {
            handoff.cancelDelivery()
            Swag.require(expect writer.waitFor(5_s))
            Swag.require(run.outcome == .Cancelled)
        }

        Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 1)
        Swag.require(frame.simulationTick() == 3 and frame.views()[0].camera.distance == 3)
        Swag.require(frame.views()[0].simulationTick.known and frame.views()[0].simulationTick.value == 3)
        Swag.require(frame.originRevision() == 22 and mirror.originRevision == 22)
        Swag.require(mirror.transforms[instance.slot].m[3, 0] == 3)
        if cancel != .AfterPublication
        {
            Swag.require(expect writer.waitFor(5_s))
            Swag.require(run.outcome == .Received)
        }
    }
}

// Reused slot generations resolve only in the world that created the reference. Its
// hand-off mirrors keep that identity even after a new change log forces a whole copy.
#test
{
    let scene = rowScene(1)
    var source, other, mirror, frame: RenderWorld
    source.extract(ref scene)
    other.extract(ref scene)
    let instance = source.instanceOf(0)
    let matching = other.instanceOf(0)
    Swag.require(instance.slot == matching.slot and instance.generation == matching.generation)
    let reference = source.referenceOf(instance)
    Swag.require(reference.isValid() and source.resolveInstance(reference).isValid())
    Swag.require(not other.resolveInstance(reference).isValid())
    let copy = source
    Swag.require(not copy.resolveInstance(reference).isValid())

    var handoff, relay: WorldHandoff
    for _ in 2
    {
        Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
        Swag.require(relay.publish(ref mirror) and relay.receive(ref frame) == 1)
        Swag.require(mirror.resolveInstance(reference).isValid() and frame.resolveInstance(reference).isValid())
        source.restartChanges()
    }

    source.remove(instance)
    let reused = source.add(0, Matrix4x4.createIdentity())
    Swag.require(reused.slot == instance.slot and reused.generation != instance.generation)
    Swag.require(not source.resolveInstance(reference).isValid())
    source.extract(ref scene)
    let extracted = source.instanceOf(0)
    Swag.require(extracted.slot == instance.slot and extracted.generation == instance.generation)
    Swag.require(not source.resolveInstance(reference).isValid())

    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(relay.publish(ref mirror) and relay.receive(ref frame) == 1)
    Swag.require(not mirror.resolveInstance(reference).isValid() and not frame.resolveInstance(reference).isValid())
}

// Duplicate edits reduce to the last live generation before motion and bounds are updated.
func checkDuplicateTransforms(slotCount: u32)
{
    let scene = rowScene(4)
    var world, mirror: RenderWorld
    world.extract(ref scene)
    let identity = Matrix4x4.createIdentity()
    for _ in 4 until slotCount
    {
        discard world.add(0, identity)
    }

    let first = world.instanceOf(0)
    let stale = world.instanceOf(1)
    let third = world.instanceOf(2)
    let fourth = world.instanceOf(3)
    world.remove(stale)
    let replacement = world.add(0, Matrix4x4.createIdentity())
    Swag.require(replacement.slot == stale.slot and replacement.generation != stale.generation)
    let reflected = Matrix4x4.createScale({-1, 1, 1})
    let collapsed = Matrix4x4.createScale({1, 1, 0})
    let teleport  = Matrix4x4.createTranslation({500, 7, 0})
    let edits: [7] InstanceTransformEdit = [{first, teleport}, {replacement, teleport}, {third, reflected},
                                            {first, Matrix4x4.createIdentity()}, {fourth, teleport},
                                            {replacement, collapsed}, {stale, teleport}]
    var expected = world
    expected.setTransform(third, reflected)
    expected.setTransform(fourth, teleport)
    expected.setTransform(replacement, collapsed)
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)

    let prior = world.changeCursor()
    let placed = world.placementRevision
    let depth = world.depthRevision
    let firstMoving = world.isMoving(first.slot)
    Swag.require(world.setTransforms(edits) == 3)
    Swag.require(world.placementRevision != placed and world.depthRevision == depth + 1)
    Swag.require(world.isMoving(first.slot) == firstMoving and world.isMoving(third.slot) and world.isMoving(replacement.slot))
    Swag.require(world.mirrored[third.slot] and world.singular[replacement.slot])
    var slots: Array!{u32}
    Swag.require(world.changedSlots(prior, ref slots) and slots.toSlice() == [third.slot, fourth.slot, replacement.slot])
    requireMirror(ref world, ref expected)
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    requireMirror(ref mirror, ref expected)

    let current = world.changeCursor()
    let revision = world.placementRevision
    Swag.require(world.setTransforms(edits) == 0)
    Swag.require(world.changeCursor().serial == current.serial and world.placementRevision == revision and world.depthRevision == depth + 1)
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 0)
}

// Exercise both dense and sparse duplicate tracking with the same effective edits.
#test
{
    checkDuplicateTransforms(4)
    checkDuplicateTransforms(32768)
}

// Disjoint workers publish only changed slots in winner order, including across journal wrap.
#[Swag.TestTag("stress")]
#test
{
    const Count = 32768_u32
    let scene = rowScene(1)
    let identity = Matrix4x4.createIdentity()
    let moved = Matrix4x4.createTranslation({2, 0, 0})
    let last = Matrix4x4.createTranslation({3, 0, 0})
    var original: RenderWorld
    original.extract(ref scene)
    var edits: Array!{InstanceTransformEdit}
    edits.add({original.instanceOf(0), moved})
    for slot in 1 until Count
    {
        edits.add({original.add(0, identity), slot % 4 == 0 ? moved : identity})
    }

    for duplicates in [false, true]
    {
        var world = original
        if duplicates
        {
            edits.add({edits[0].instance, last})
        }

        // Start just before the ring's end. The test only reads the new entries.
        world.changeEnd = world.changeRing.count - 2
        let prior = world.changeCursor()
        let depth = world.depthRevision
        Swag.require(world.setTransforms(edits.toSlice()) == Count / 4 and world.depthRevision == depth + 1)
        var journal: Array!{u32}
        Swag.require(world.changedSlots(prior, ref journal) and journal.count == Count / 4)
        for slot, index in journal
        {
            let expected = duplicates ? cast(u32, (index + 1) % journal.count) * 4 : cast(u32, index) * 4
            Swag.require(slot == expected)
        }

        requireMatrix(world.transforms[0], duplicates ? last : moved, 0)
        for slot in 1 until Count
        {
            requireMatrix(world.transforms[slot], slot % 4 == 0 ? moved : identity, 0)
        }

        let current = world.changeCursor()
        Swag.require(world.setTransforms(edits.toSlice()) == 0)
        Swag.require(world.changeCursor().serial == current.serial and world.depthRevision == depth + 1)
    }
}

// Replaying a game transform column only publishes effective changes.
#test
{
    const Count = 1000_u32
    let scene = rowScene(Count)
    var source, mirror: RenderWorld
    source.extract(ref scene)
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    let change = source.changeCursor()
    let placed = source.placementRevision
    let depth  = source.depthRevision
    for _ in 100
    {
        for node in Count
        {
            source.setTransform(source.instanceOf(node), Matrix4x4.createTranslation({cast(f32, node), 0, 0}))
        }
    }

    Swag.require(source.changeCursor().serial == change.serial and source.changeCursor().origin == change.origin)
    Swag.require(source.placementRevision == placed and source.depthRevision == depth)
    Swag.require(not source.isMoving(0) and not source.isMoving(Count - 1))
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 0)

    let reflected = Matrix4x4.createScale({-1, 1, 1})
    let collapsed = Matrix4x4.createScale({1, 1, 0})
    for node in 10_u32
    {
        let handle = source.instanceOf(node)
        let transform = node & 1 ? reflected : collapsed
        source.setTransform(handle, transform)
        source.setTransform(handle, transform)
    }

    let writing = handoff.writer
    Swag.require(handoff.publish(ref source))
    Swag.require(not handoff.packets[writing].full and handoff.packets[writing].records.count == 10 and
                 handoff.packets[writing].log.count == 10)
    Swag.require(handoff.receive(ref mirror) == 1)
    requireMirror(ref mirror, ref source)
    Swag.require(mirror.singular[0] and mirror.mirrored[1] and mirror.isMoving(0) and mirror.isMoving(1))
    Swag.require(not mirror.isMoving(10))
}

// Moving 10,000 skinned placements carries their transforms through both mirrors.
// Editing one palette then carries just that palette.
#[Swag.TestTag("stress")]
#test
{
    const Rigs    = 10000_u32
    const Joints  = 100_u32
    const Weights = 8_u32
    const Elements = Joints * 3 + Weights / 4
    let scene = rowScene(0)
    var source, mirror, frame: RenderWorld
    source.extract(ref scene)
    let identity = Matrix4x4.createIdentity()
    var handles: Array!{InstanceHandle}
    for _ in Rigs
    {
        handles.add(source.addDeformed(0, identity, jointCount: Joints, weightCount: Weights))
    }

    var handoff, relay: WorldHandoff
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(relay.publish(ref mirror) and relay.receive(ref frame) == 1)
    for handle, index in handles
    {
        source.setTransform(handle, Matrix4x4.createTranslation({cast(f32, index + 1), 0, 0}))
    }

    let moved = handoff.writer
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.packets[moved].records.count == Rigs and handoff.packets[moved].deformation.isEmpty())
    Swag.require(handoff.receive(ref mirror) == 1)
    let forwarded = relay.writer
    Swag.require(relay.publish(ref mirror))
    Swag.require(relay.packets[forwarded].records.count == Rigs and relay.packets[forwarded].deformation.isEmpty())
    Swag.require(relay.receive(ref frame) == 1)
    requireMirror(ref frame, ref source)

    var joints: [Joints] Matrix4x4
    Slice.fill(joints, identity)
    joints[Joints - 1] = Matrix4x4.createTranslation({0, 3, 0})
    let edited = handles[7]
    source.setJointMatrices(edited, joints)
    source.setMorphWeights(edited, [0.75_f32])
    source.setTransform(handles[8], identity)
    let editedPacket = handoff.writer
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.packets[editedPacket].records.count == 2 and handoff.packets[editedPacket].deformation.count == Elements)
    Swag.require(handoff.receive(ref mirror) == 1)
    let editedRelay = relay.writer
    Swag.require(relay.publish(ref mirror))
    Swag.require(relay.packets[editedRelay].deformation.count == Elements)
    Swag.require(relay.receive(ref frame) == 1)
    Swag.require(frame.deformationData() == source.deformationData())
}

// A palette displaced by slot growth can serve a new instance without disturbing either mirror.
#test
{
    let scene = rowScene(0)
    var source, mirror: RenderWorld
    source.extract(ref scene)
    let identity = Matrix4x4.createIdentity()
    let small    = source.addDeformed(0, identity, jointCount: 2, weightCount: 4)
    let stable   = source.addDeformed(0, identity, jointCount: 1, weightCount: 1)
    source.setMorphWeights(small, [0.25_f32])
    source.setMorphWeights(stable, [0.5_f32])
    let previous = source.deformationOf(small.slot)
    var handoff: WorldHandoff
    var relay:   [2] WorldHandoff
    var frames:  [2] RenderWorld
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    for ref stream, index in relay
    {
        Swag.require(stream.publish(ref mirror) and stream.receive(ref frames[index]) == 1)
    }

    source.remove(small)
    let grown = source.addDeformed(0, identity, jointCount: 4, weightCount: 4)
    Swag.require(grown.slot == small.slot and grown.generation != small.generation)
    source.setMorphWeights(grown, [0.75_f32])
    let allocated = source.deformationData().count
    let replacement = source.addDeformed(0, identity, jointCount: 2, weightCount: 4)
    let reused      = source.deformationOf(replacement.slot)
    Swag.require(reused.joints == previous.joints and source.deformationData().count == allocated)
    Swag.require(source.deformationData()[reused.weights].x == 0)
    source.setMorphWeights(replacement, [0.125_f32])
    let grownRange  = source.deformationOf(grown.slot)
    let stableRange = source.deformationOf(stable.slot)

    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    for ref stream, index in relay
    {
        let frame = ref frames[index]
        Swag.require(frame.contains(small) and frame.deformationData()[previous.weights].x == 0.25)
        Swag.require(stream.publish(ref mirror) and stream.receive(frame) == 1)
        requireMirror(frame, ref source)
        Swag.require(not frame.contains(small) and frame.contains(replacement) and frame.contains(grown))
        Swag.require(frame.deformationData()[reused.weights].x == 0.125 and
                     frame.deformationData()[grownRange.weights].x == 0.75 and
                     frame.deformationData()[stableRange.weights].x == 0.5)
    }
}

// Removing and replacing the last skinned instance reuses its palette allocation.
// The mirror keeps the persistent instance and uploads a bounded array.
#test
{
    let scene = rowScene(0)
    var source, mirror: RenderWorld
    source.extract(ref scene)
    let identity   = Matrix4x4.createIdentity()
    let persistent = source.addDeformed(0, identity, jointCount: 1, weightCount: 1)
    source.setJointMatrices(persistent, [Matrix4x4.createTranslation({3, 0, 0})])
    source.setMorphWeights(persistent, [0.25_f32])
    let stable = source.deformationOf(persistent.slot)
    var handoff: WorldHandoff

    for cycle in 8
    {
        let joints = cycle % 2 ? 32_u32 : 128_u32
        let tail   = source.addDeformed(0, identity, jointCount: joints, weightCount: 1)
        let range  = source.deformationOf(tail.slot)
        Swag.require(range.joints == 4 and source.deformationData().count == 4 + 128 * 3 + 1)
        Swag.require(source.deformationData()[range.weights].x == 0)
        source.setMorphWeights(tail, [0.75_f32])
        Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
        Swag.require(mirror.contains(tail) and mirror.deformationData()[range.weights].x == 0.75)

        source.remove(tail)
        Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
        Swag.require(mirror.slotCount() == 1 and not mirror.contains(tail))
        Swag.require(mirror.deformationData().count == 4 + 128 * 3 + 1)
        Swag.require(mirror.contains(persistent) and mirror.isMoving(persistent.slot))
        Swag.require(mirror.deformationData()[stable.joints] == Vector4{1, 0, 0, 3})
        Swag.require(mirror.deformationData()[stable.weights].x == 0.25)
    }
}

// A successor can be seen after a scan missed its predecessor's readiness flag.
#test
{
    var scene = rowScene(1)
    var source, mirror: RenderWorld
    var handoff:        WorldHandoff
    source.extract(ref scene)
    let first = handoff.writer
    Swag.require(handoff.publish(ref source))
    let moved = source.instanceOf(0)
    source.setTransform(moved, Matrix4x4.createTranslation({0, 3, 0}))
    Swag.require(handoff.publish(ref source))

    // Model the stale flag observed when the full snapshot became ready during the scan.
    let ready = handoff.states[first]
    handoff.states[first] = handoff.states[handoff.writer]
    let applied = handoff.receive(ref mirror)
    handoff.states[first] = ready
    Swag.require(applied == 0 and mirror.instanceCount() == 0)
    Swag.require(handoff.receive(ref mirror) == 2)
    requireMirror(ref mirror, ref source)
    Swag.require(mirror.changeOrigin == source.changeOrigin and mirror.changeEnd == source.changeEnd)
}

// A placement update carries no light tables through either hop of the relay.
#[Swag.TestTag("stress")]
#test
{
    let scene = rowScene(1)
    var source, mirror, relayed: RenderWorld
    source.extract(ref scene)
    var handoff, relay: WorldHandoff
    let identity = Matrix4x4.createIdentity()
    let moved = Matrix4x4.createTranslation({2, 0, 0})
    let light = source.addLight(Light{range: 8}, identity)
    let fog = source.addFogVolume(FogVolume{density: 0.25}, identity)
    for _ in 9999
    {
        discard source.addLight(Light{}, identity)
    }

    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(relay.publish(ref mirror) and relay.receive(ref relayed) == 1)
    for step in 4
    {
        source.setTransform(source.instanceOf(0), Matrix4x4.createTranslation({cast(f32, step + 1), 0, 0}))
        let outgoing = handoff.writer
        Swag.require(handoff.publish(ref source))
        Swag.require(handoff.packets[outgoing].lights.count == 0 and handoff.packets[outgoing].lightGenerations.count == 0)
        Swag.require(handoff.receive(ref mirror) == 1)
        let forwarded = relay.writer
        Swag.require(relay.publish(ref mirror))
        Swag.require(relay.packets[forwarded].lights.count == 0 and relay.packets[forwarded].lightGenerations.count == 0)
        Swag.require(relay.receive(ref relayed) == 1)
        requireMirror(ref relayed, ref source)
        requireVector(relayed.lightPosition(light), {})
        Swag.require(relayed.containsFogVolume(fog))
    }

    // A fog edit does not copy the light catalog, including when a mirror forwards it.
    source.setFogVolumeTransform(fog, moved)
    let fogPacket = handoff.writer
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.packets[fogPacket].lights.isEmpty() and handoff.packets[fogPacket].lightGenerations.isEmpty())
    Swag.require(handoff.receive(ref mirror) == 1)
    let fogRelay = relay.writer
    Swag.require(relay.publish(ref mirror))
    Swag.require(relay.packets[fogRelay].lights.isEmpty() and relay.packets[fogRelay].lightGenerations.isEmpty())
    Swag.require(relay.receive(ref relayed) == 1)
    requireVector(relayed.fogVolumes.records[fog.slot].center, {2, 0, 0})
    Swag.require(relayed.lightCount() == 10000 and relayed.containsLight(light))

    // Two edits to one light carry one record, with its generation, across both hops.
    source.setLight(light, Light{range: 13})
    source.setLightTransform(light, moved)
    let lightPacket = handoff.writer
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.packets[lightPacket].lights.count == 1 and handoff.packets[lightPacket].lightGenerations.count == 1)
    Swag.require(handoff.receive(ref mirror) == 1)
    let lightRelay = relay.writer
    Swag.require(relay.publish(ref mirror))
    Swag.require(relay.packets[lightRelay].lights.count == 1 and relay.packets[lightRelay].lightGenerations.count == 1)
    Swag.require(relay.receive(ref relayed) == 1)
    requireVector(relayed.lightPosition(light), {2, 0, 0})
    Swag.require(relayed.lights.records[light.slot].range == 13 and relayed.lightCount() == 10000)

    source.setLightTransform(light, moved)
    source.removeFogVolume(fog)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(relay.publish(ref mirror) and relay.receive(ref relayed) == 1)
    requireVector(relayed.lightPosition(light), {2, 0, 0})
    Swag.require(not relayed.containsFogVolume(fog))

    // A remove and add can occupy one slot in a packet, but the new generation must win.
    source.removeLight(light)
    let reused = source.addLight(Light{range: 16}, identity)
    let reusedPacket = handoff.writer
    Swag.require(reused.slot == light.slot and reused.generation != light.generation)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.packets[reusedPacket].lights.count == 1)
    Swag.require(handoff.receive(ref mirror) == 1)
    Swag.require(relay.publish(ref mirror) and relay.receive(ref relayed) == 1)
    Swag.require(not relayed.containsLight(light) and relayed.containsLight(reused))
    Swag.require(relayed.lights.records[reused.slot].range == 16)

    // A dense edit burst carries each slot once, and both ordered journal entries per slot.
    const DenseLights = 256_u32
    var order: [DenseLights] u32
    for ref slot, index in order
    {
        deref slot = 1 + cast(u32, index) * 17 % DenseLights
        let edited = LightHandle{deref slot, source.lights.generations[deref slot]}
        source.setLight(edited, Light{range: cast(f32, 32 + index)})
        source.setLightTransform(edited, moved)
    }

    let dense = handoff.writer
    Swag.require(handoff.publish(ref source))
    let direct = ref handoff.packets[dense]
    Swag.require(not direct.fullLights and direct.lightSlots.toSlice() == order[0 until DenseLights])
    Swag.require(direct.lightLog.count == 2 * DenseLights)
    for slot, index in order
    {
        Swag.require(direct.lightLog[index * 2] == slot and direct.lightLog[index * 2 + 1] == slot)
    }

    Swag.require(handoff.receive(ref mirror) == 1)
    let denseRelay = relay.writer
    Swag.require(relay.publish(ref mirror))
    let forwardedDense = ref relay.packets[denseRelay]
    Swag.require(not forwardedDense.fullLights and forwardedDense.lightSlots.toSlice() == order[0 until DenseLights])
    Swag.require(forwardedDense.lightLog.count == 2 * DenseLights and relay.receive(ref relayed) == 1)
    for slot, index in order
    {
        Swag.require(relayed.lights.records[slot].range == cast(f32, 32 + index))
    }

    // Hold both packets while the writer wraps the journal. A rejected publication does not
    // advance the cursor. The reader can still apply the queued edits before the full table.
    for x in [3_f32, 4]
    {
        source.setLightTransform(reused, Matrix4x4.createTranslation({x, 0, 0}))
        Swag.require(handoff.publish(ref source))
    }

    let wrapped = source.lights.changes.count
    for index in wrapped + 1
    {
        source.setLightTransform(reused, Matrix4x4.createTranslation({cast(f32, index), 0, 0}))
    }

    Swag.require(not handoff.publish(ref source) and handoff.receive(ref mirror) == 2)
    Swag.require(relay.publish(ref mirror) and relay.receive(ref relayed) == 1)
    requireVector(relayed.lightPosition(reused), {4, 0, 0})

    let recovery = handoff.writer
    Swag.require(handoff.publish(ref source))
    Swag.require(not handoff.packets[recovery].full and handoff.packets[recovery].fullLights)
    Swag.require(handoff.packets[recovery].lights.count == 10000 and handoff.packets[recovery].lightLog.isEmpty())
    let directRecords = cast(u64, handoff.packets[recovery].lights.toSlice().buffer)
    let directGenerations = cast(u64, handoff.packets[recovery].lightGenerations.toSlice().buffer)
    Swag.require(handoff.receive(ref mirror) == 1)
    Swag.require(cast(u64, mirror.lights.records.toSlice().buffer) == directRecords)
    Swag.require(cast(u64, mirror.lights.generations.toSlice().buffer) == directGenerations)
    let forwarded = relay.writer
    Swag.require(relay.publish(ref mirror))
    Swag.require(not relay.packets[forwarded].full and relay.packets[forwarded].fullLights)
    let relayRecords = cast(u64, relay.packets[forwarded].lights.toSlice().buffer)
    let relayGenerations = cast(u64, relay.packets[forwarded].lightGenerations.toSlice().buffer)
    Swag.require(relay.receive(ref relayed) == 1)
    Swag.require(cast(u64, relayed.lights.records.toSlice().buffer) == relayRecords)
    Swag.require(cast(u64, relayed.lights.generations.toSlice().buffer) == relayGenerations)
    requireVector(relayed.lightPosition(reused), {cast(f32, wrapped), 0, 0})

    source.setLightTransform(reused, moved)
    let resumed = handoff.writer
    Swag.require(handoff.publish(ref source))
    Swag.require(not handoff.packets[resumed].fullLights and handoff.packets[resumed].lights.count == 1)
    Swag.require(handoff.receive(ref mirror) == 1)
    let resumedRelay = relay.writer
    Swag.require(relay.publish(ref mirror))
    Swag.require(not relay.packets[resumedRelay].fullLights and relay.packets[resumedRelay].lights.count == 1)
    Swag.require(relay.receive(ref relayed) == 1)
    requireVector(relayed.lightPosition(reused), {2, 0, 0})

    source.extract(ref scene)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(relay.publish(ref mirror) and relay.receive(ref relayed) == 1)
    Swag.require(relayed.lightCount() == 0 and not relayed.containsLight(light))
}

// Light and fog edits reach the mirror even when geometry has stopped changing.
#test
{
    var source, mirror, relayed: RenderWorld
    var handoff, relay: WorldHandoff
    let identity = Matrix4x4.createIdentity()
    let position = Vector3{1, 2, 3}
    let moved    = Matrix4x4.createTranslation(position)
    let cursor   = source.changeCursor()

    let light = source.addLight(Light{}, identity)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1 and mirror.containsLight(light))
    Swag.require(relay.publish(ref mirror))
    Swag.require(relay.receive(ref relayed) == 1 and relayed.containsLight(light))

    let fog = source.addFogVolume(FogVolume{}, identity)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1 and mirror.containsFogVolume(fog))
    source.setLightTransform(light, moved)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1)
    requireVector(mirror.lightPosition(light), position)

    source.setFogVolumeTransform(fog, moved)
    Swag.require(handoff.publish(ref source))
    source.setLight(light, Light{range: 8})
    Swag.require(handoff.publish(ref source))
    source.setFogVolume(fog, FogVolume{shape: .Sphere, density: 0.25})
    source.setLight(light, Light{range: 12})
    Swag.require(not handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 2)
    requireVector(mirror.fogVolumes.records[fog.slot].center, position)
    Swag.require(mirror.lights.records[light.slot].range == 8)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1)
    Swag.require(mirror.fogVolumes.records[fog.slot].volume.shape == .Sphere)
    Swag.require(mirror.fogVolumes.records[fog.slot].volume.density == 0.25)
    Swag.require(mirror.lights.records[light.slot].range == 12)
    requireVector(mirror.lightPosition(light), position)

    source.removeFogVolume(fog)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1 and not mirror.containsFogVolume(fog))
    source.removeLight(light)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1 and not mirror.containsLight(light))
    Swag.require(relay.publish(ref mirror))
    Swag.require(relay.receive(ref relayed) == 1 and not relayed.containsLight(light))
    Swag.require(mirror.changeOrigin == cursor.origin and mirror.changeEnd == cursor.serial)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 0)
}

// A node carrying just a light can move without advancing the placement revision.
#test
{
    var scene: Scene
    scene.lights.add(Light{})
    scene.nodes.add(Node{light: 0})
    scene.roots.add(0)
    var source, mirror: RenderWorld
    var handoff:        WorldHandoff
    source.extract(ref scene)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1)
    let light    = source.lightOf(0)
    let revision = source.placementRevision
    let position = Vector3{2, 0, 0}
    scene.nodes[0].translation = position
    discard source.refresh(ref scene, [0_u32])
    Swag.require(source.placementRevision == revision)
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receive(ref mirror) == 1)
    requireVector(mirror.lightPosition(light), position)
}

// Moving a light leaves identical skin matrices out of the hand-off. A joint rotation
// changes a skinned pose even if its symmetric local box stays the same.
#test
{
    var scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    const NodeIndex = 0_u32
    let joint = scene.skins[scene.nodes[NodeIndex].skin].joints[0]
    scene.nodes[NodeIndex].instances.add([Transform3.Identity, Transform3.Identity])
    let lightNode = cast(u32, scene.nodes.count)
    scene.lights.add(Light{})
    scene.nodes.add(Node{light: 0})
    scene.roots.add(lightNode)

    var world, mirror: RenderWorld
    world.extract(ref scene)
    let instances: [2] InstanceHandle = [world.instancesOf(NodeIndex)[0], world.instancesOf(NodeIndex)[1]]
    let rest = world.localBox(instances[0].slot)
    var handoff:   WorldHandoff
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)

    let before = world.changeCursor()
    scene.nodes[lightNode].translation = {0, 3, 0}
    world.refresh(ref scene, [lightNode])
    let lightPacket = handoff.writer
    Swag.require(handoff.publish(ref world))
    Swag.require(handoff.packets[lightPacket].deformation.isEmpty())
    Swag.require(handoff.receive(ref mirror) == 1)
    Swag.require(world.changeCursor().serial == before.serial)

    scene.nodes[joint].rotation = {1, 0, 0, 0}
    world.refresh(ref scene, [joint])
    var slots: Array!{u32}
    Swag.require(world.changedSlots(before, ref slots) and slots.count == 2)
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    for instance in instances
    {
        let local = mirror.localBox(instance.slot)
        Swag.require(local.center == rest.center and local.extent == rest.extent)
        Swag.require(mirror.isMoving(instance.slot))
    }

    let rig  = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.bind(ref world)
    pose.evaluate(ref world)
    let evaluated = world.changeCursor()
    pose.evaluate(ref world)
    Swag.require(world.changeCursor().serial == evaluated.serial)
}

// Animation only publishes a placement revision for an actual model transform change.
// A joint-only pose still reaches the reader without invalidating the static placements.
#test
{
    let scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    let rig   = AnimationRig.create(ref scene)
    var world, mirror: RenderWorld
    world.extract(ref scene)
    for index in 32
    {
        discard world.add(0, Matrix4x4.createTranslation({cast(f32, index), 2, 0}))
    }

    var first = AnimationInstance.create(ref rig)
    first.players.add(AnimationPlayer{clip: 0, looping: false})
    first.bind(ref world)
    first.evaluate(ref world)
    let handle = world.instancesOf(0)[0]
    var second = AnimationInstance.create(ref rig)
    second.attach(ref world)
    let other = second.items[0].instance()
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    let revision = world.placementRevision

    first.evaluate(ref world)
    Swag.check(world.placementRevision == revision)
    Swag.check(handoff.publish(ref world) and handoff.receive(ref mirror) == 0)

    var animator = Animator{batchSize: 1}
    let instances: [2] *AnimationInstance = [ref first, ref second]
    expect animator.evaluate(instances, ref world)
    Swag.check(world.placementRevision == revision)
    Swag.check(handoff.publish(ref world) and handoff.receive(ref mirror) == 0)

    let before    = world.changeCursor()
    let transform = world.transform(handle)
    first.players[0].time = 0.5
    expect animator.evaluate(instances, ref world)
    var slots: Array!{u32}
    Swag.check(world.changedSlots(before, ref slots) and slots.count > 0)
    for slot in slots
    {
        Swag.check(slot == handle.slot)
    }

    Swag.check(world.placementRevision == revision)
    Swag.check(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    requireMatrix(mirror.transform(handle), transform, 0)
    Swag.check(mirror.deformationData() == world.deformationData())

    let root  = Matrix4x4.createTranslation({4, 0, 0})
    let moved = world.transform(other).multiplied(root)
    second.root = root
    expect animator.evaluate(instances, ref world)
    Swag.check(world.placementRevision != revision)
    Swag.check(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    requireMatrix(mirror.transform(other), moved, 0)
}

// Reapplying weights and local bounds leaves the change log at the same slot revision.
#test
{
    let scene = rowScene(0)
    var world: RenderWorld
    world.extract(ref scene)
    let instance = world.addDeformed(0, Matrix4x4.createIdentity(), 0, 5)
    let bounds   = scene.meshes[0].bounds()
    world.setMorphWeights(instance, [0.25_f32])
    world.setLocalBounds(instance, bounds)
    let cursor = world.changeCursor()
    world.setMorphWeights(instance, [0.25_f32, 0, 0, 0, 0])
    world.setLocalBounds(instance, bounds)
    Swag.require(world.changeCursor().serial == cursor.serial)

    world.setMorphWeights(instance, [])
    Swag.require(world.changeCursor().serial == cursor.serial + 1)
    Swag.require(world.deformationData()[world.deformationOf(instance.slot).weights].x == 0)
}

// Only the instances that can leave the box of their mesh keep a box of their own, on both sides
// of a hand-off, and a reused or dropped slot returns to the box of its mesh.
#test
{
    let scene = rowScene(0)
    var world, mirror: RenderWorld
    world.extract(ref scene)
    var handoff: WorldHandoff
    let rigid = world.add(0, Matrix4x4.createIdentity())
    let moved = world.add(0, Matrix4x4.createIdentity())
    let morph = world.addDeformed(0, Matrix4x4.createIdentity(), 0, 5)
    let rest  = world.meshBoxes[0]
    Swag.require(world.ownBoxes.count == 1 and world.localBox(morph.slot) == rest)
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)

    let far = Bounds{{-40, 0, 0}, {-30, 1, 1}}
    world.setLocalBounds(moved, far)
    world.setLocalBounds(morph, far)
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    for each in [world, mirror]
    {
        Swag.require(each.ownBoxes.count == 2 and each.localBox(rigid.slot) == rest)
        Swag.require(each.localBox(moved.slot) == WorldBox.from(far) and each.localBox(morph.slot) == WorldBox.from(far))
    }

    world.remove(moved)
    let reused = world.add(0, Matrix4x4.createIdentity())
    world.remove(morph)
    Swag.require(reused.slot == moved.slot and world.localBox(reused.slot) == rest and world.ownBoxes.isEmpty())
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    Swag.require(mirror.localBox(reused.slot) == rest and mirror.ownBoxes.isEmpty())
}

// A mirror continues the change log of its source, and so does a mirror of that mirror: the
// frame slots of a view, each fed by its own hand-off relaying the world a program hands over,
// share that log. A renderer alternating between the slots then reads the slots changed since
// the world it drew last, on whichever slot it reads them, instead of comparing every slot.
#test
{
    var scene = rowScene(64)
    var source, relayed: RenderWorld
    source.extract(ref scene)
    var handoff: WorldHandoff
    var slots:   [2] RenderWorld
    var relays:  [2] WorldHandoff

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)

    let moved = source.instanceOf(5)
    for frame in 6
    {
        if frame
        {
            source.setTransform(moved, Matrix4x4.createTranslation({0, cast(f32, frame), 0}))
        }

        Swag.require(handoff.publish(ref source))
        discard handoff.receive(ref relayed)
        let slot = frame % 2
        Swag.require(relays[slot].publish(ref relayed))
        discard relays[slot].receive(ref slots[slot])
        let world = ref slots[slot]
        requireMirror(world, ref source)
        Swag.require(world.changeOrigin == source.changeOrigin and world.changeEnd == source.changeEnd)
        Swag.require(world.placementRevision == source.placementRevision and world.depthRevision == source.depthRevision)

        // Past the first frame, the draw table takes the moved slot alone, from either slot.
        expect renderer.uploadDrawTable(world)
        if frame
        {
            Swag.require(renderer.drawTable().changes.count != 0)
            for changed in renderer.drawTable().changes
            {
                Swag.require(changed == moved.slot)
            }
        }

        for index in world.slotCount()
        {
            requireMatrix(matrixOf(renderer.drawTable().records[index].model), world.transforms[index], 0)
        }
    }
}

// A stalled reader retains no extra slot snapshots. Recovery deduplicates a retained delta
// and falls back to a full snapshot when the source's finite change log has wrapped.
#test
{
    var scene = rowScene(64)
    for overflow in [false, true]
    {
        var source, mirror: RenderWorld
        var handoff:        WorldHandoff
        source.extract(ref scene)
        let identity = Matrix4x4.createIdentity()
        let moving   = source.instanceOf(1)
        let old      = source.addDeformed(0, identity, jointCount: 0, weightCount: 1)
        Swag.require(handoff.publish(ref source))
        Swag.require(handoff.receive(ref mirror) == 1)
        for frame in 2
        {
            source.setTransform(moving, Matrix4x4.createTranslation({0, cast(f32, frame + 1), 0}))
            Swag.require(handoff.publish(ref source))
        }

        source.remove(old)
        let reused = source.addDeformed(0, identity, jointCount: 0, weightCount: 4)
        Swag.require(reused.slot == old.slot and reused.generation != old.generation)
        let writes = overflow ? source.changeRing.count : 64
        let writer = handoff.writer
        for index in writes
        {
            source.setTransform(moving, Matrix4x4.createTranslation({0, 3 + cast(f32, index), 0}))
            source.setMorphWeights(reused, [cast(f32, index + 1)])
            Swag.require(not handoff.publish(ref source))
        }

        with handoff.packets[writer]
        {
            Swag.require(.records.isEmpty() and .deformation.isEmpty() and .log.isEmpty())
        }

        Swag.require(handoff.receive(ref mirror) == 2)
        let cursor = mirror.changeCursor()
        Swag.require(handoff.publish(ref source))
        let packet = ref handoff.packets[writer]
        Swag.require(packet.full == overflow)
        if not overflow
        {
            Swag.require(packet.records.count == 2 and packet.deformation.count == 1)
            Swag.require(packet.log.count == 2 * writes + 2)
        }

        Swag.require(handoff.receive(ref mirror) == 1)
        requireMirror(ref mirror, ref source)
        Swag.require(not mirror.contains(old) and mirror.contains(reused))
        let weights = mirror.deformFirst[reused.slot]
        Swag.require(mirror.deformation[weights].x == cast(f32, writes))
        Swag.require(mirror.changeOrigin == source.changeOrigin and mirror.changeEnd == source.changeEnd)
        var changes: Array!{u32}
        Swag.require(mirror.changedSlots(cursor, ref changes) == (not overflow))
        if not overflow
        {
            Swag.require(changes.count == 2 * writes + 2)
        }

        // Further packets must continue the recovered log.
        let recovered = mirror.changeCursor()
        source.setMorphWeights(reused, [0.5_f32])
        Swag.require(handoff.publish(ref source))
        Swag.require(handoff.receive(ref mirror) == 1)
        changes.clear()
        Swag.require(mirror.changedSlots(recovered, ref changes) and
                     changes.count == 1 and
                     changes[0] == reused.slot)
        Swag.require(mirror.deformation[weights].x == 0.5)
    }
}

// What the thread that changes a world shares with the thread that renders its mirror.
struct HandoffRun
{
    source:  RenderWorld
    handoff: WorldHandoff
    handles: Array!{InstanceHandle}
    frames:  u32
    done:    u32     // Raised atomically when the writer finishes.
}

// Slots every frame moves together, all to the frame's number.
const BandSlots = 32_u32

// Changes the source every frame and publishes it without waiting for the reader: the band of
// slots moves to the frame's number, a few other instances move, and now and then the last
// instances leave and come back.
func changeWorld(thread: *const Threading.Thread)
{
    let run   = cast(*HandoffRun, unwrap thread.userParam)
    var state = 12345_u32
    for frame in 1 to run.frames
    {
        let x = cast(f32, frame)
        for index in BandSlots
        {
            run.source.setTransform(run.handles[index], Matrix4x4.createTranslation({x, cast(f32, index), 0}))
        }

        for _ in 4
        {
            state = state * #wrap 1664525 + #wrap 1013904223
            let index = BandSlots + (state >> 8) % (cast(u32, run.handles.count) - BandSlots)
            run.source.setTransform(run.handles[index], Matrix4x4.createTranslation({x, 0, 1}))
        }

        if frame % 8 == 0
        {
            let last = run.handles.count - 1
            for index in last - 3 to last
            {
                run.source.remove(run.handles[index])
            }

            for index in last - 3 to last
            {
                run.handles[index] = run.source.add(0, Matrix4x4.createTranslation({x, 0, 2}))
            }
        }

        discard run.handoff.publish(ref run.source)
    }

    Swag.require(run.handoff.deliver(ref run.source) == .Received)

    Swag.atomicStore(ref run.done, 1_u32)
}

// A world changed every frame on one thread and rendered on another through the hand-off: the
// renderer never waits for the writer, each mirror it draws is one frame of the source as a
// whole, the frames it sees only go forward, and once the writer stops, the mirror and the
// draw table are the source's last frame. Repeated, so that the threads interleave every way.
#test
{
    const Runs   = 24
    const Frames = 200_u32

    var scene           = rowScene(512)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    var applied, held: u64
    for _ in Runs
    {
        var run = Memory.new!{HandoffRun}()
        defer Memory.delete(run)
        run.frames = Frames
        run.source.extract(ref scene)
        for node in scene.nodes.count
        {
            run.handles.add(run.source.instanceOf(cast(u32, node)))
        }

        var mirror: RenderWorld
        var thread: Threading.Thread
        expect thread.init(ref changeWorld, run)
        expect thread.start()
        var seen = 0_f32
        for
        {
            let finished = Swag.atomicLoad(ref run.done) != 0
            let count    = run.handoff.receive(ref mirror)
            Swag.require(count <= 2)
            applied += count
            if count
            {
                // The band moved together: one frame, never an earlier one.
                let frame = mirror.transforms[0].m[3, 0]
                Swag.require(frame >= seen)
                for index in BandSlots
                {
                    Swag.require(mirror.transforms[index].m[3, 0] == frame and mirror.transforms[index].m[3, 1] == cast(f32, index))
                }

                seen = frame
                expect renderer.uploadDrawTable(ref mirror)
            }

            if finished
            {
                break
            }

            Threading.Thread.sleep(1_ms)
        }

        thread.wait()
        held += run.handoff.published
        Swag.require(seen == cast(f32, Frames))
        requireMirror(ref mirror, ref run.source)
        for slot in mirror.slotCount()
        {
            requireMatrix(matrixOf(renderer.drawTable().records[slot].model), mirror.transforms[slot], 0)
        }
    }

    Swag.require(applied == held)
}

// Animated materials reach the mirror when nothing moves, and a still source publishes nothing.
#test
{
    var scene = rowScene(2)
    var source, mirror: RenderWorld
    source.extract(ref scene)
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(not mirror.material(3))

    let shiny = Material{metallic: 0.25}
    Swag.require(source.placeMaterial(3, ref shiny, 0))
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require((unwrap mirror.material(3)).metallic == 0.25)
    Swag.require(mirror.materialRevision == source.materialRevision)
    Swag.require(not source.placeMaterial(3, ref shiny, 0))
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 0)
}

// A mirror preserves ordered edits across its ring boundary and discards an oversized delta log.
#test
{
    let scene = rowScene(8)
    var mirror: RenderWorld
    mirror.extract(ref scene)
    let capacity = mirror.changeRing.count
    let first = ChangeCursor{origin: 42, serial: capacity - 2}
    mirror.continueChanges(first.origin, first.serial, [7_u32, 1, 7])
    let next = mirror.changeCursor()
    mirror.continueChanges(next.origin, next.serial, [0_u32, 7])
    var slots: Array!{u32}
    Swag.require(mirror.changedSlots(first, ref slots) and Slice.equals(slots.toSlice(), [7_u32, 1, 7, 0, 7]))
    slots.clear()
    Swag.require(mirror.changedSlots(next, ref slots) and Slice.equals(slots.toSlice(), [0_u32, 7]))

    let before = mirror.changeCursor()
    var oversized: Array!{u32}
    oversized.resize(capacity + 1)
    mirror.continueChanges(before.origin, before.serial, oversized.toSlice())
    let after = mirror.changeCursor()
    Swag.require(after.origin == before.origin and after.serial == before.serial + oversized.count)
    slots.clear()
    Swag.require(not mirror.changedSlots(before, ref slots) and slots.isEmpty())
    Swag.require(mirror.changedSlots(after, ref slots) and slots.isEmpty())
}

// Large local draw-table journals can repeat slots while an independent reader still needs
// the ordered edits. Compare both CPU mirrors against a full refresh through wrap and recovery.
#test
{
    var device, referenceDevice: RecordingDevice
    let gpu: IDevice = ref device
    let referenceGpu:            IDevice = ref referenceDevice
    var table, reference:        DrawTable
    defer
    {
        table.release(gpu)
        reference.release(referenceGpu)
    }

    const Slots = 2048_u32
    const Moved = 1000_u32
    let scene = rowScene(Slots)
    var world: RenderWorld
    world.extract(ref scene)
    expect table.upload(gpu, ref world, true)
    expect reference.upload(referenceGpu, ref world, true)
    var wrapped          = false
    var journal: Array!{u32}
    let sweeps:  [5] u32 = [5000, 5000, 5000, 18000, 1]
    let unique:  [5] u64 = [Moved, Moved, Moved, 0, 1]
    for visits, step in sweeps
    {
        let cursor = world.changeCursor()
        if step == 2
        {
            let added = world.add(0, Matrix4x4.createTranslation({3000, 0, 0}))
            Swag.require(added.slot == Slots)
        }

        for change in visits
        {
            let slot     = (change % Moved * 257) % Slots
            let position = Vector3{cast(f32, slot), cast(f32, step * 20000 + change + 1), 0}
            world.setTransform(world.instanceOf(slot), Matrix4x4.createTranslation(position))
        }

        expect table.upload(gpu, ref world, true)
        reference.cursor = {}
        expect reference.upload(referenceGpu, ref world, true)
        let end = world.changeCursor()
        Swag.require(table.cursor == end and table.changes.count == unique[step])
        Swag.require(table.records.count == reference.records.count and table.cullRecords.count == reference.cullRecords.count)
        Swag.require(table.meshCounts.toSlice() == reference.meshCounts.toSlice())
        for slot in world.slotCount()
        {
            Swag.require(Memory.bytesEqual(ref table.records[slot], ref reference.records[slot]))
            Swag.require(Memory.bytesEqual(ref table.cullRecords[slot], ref reference.cullRecords[slot]))
        }

        let capacity = world.changeRing.count
        journal.clear()
        if world.changedSlots(cursor, ref journal)
        {
            Swag.require(visits < capacity and journal.count == visits + (step == 2 ? 1 : 0))
            let first = step == 2 ? 1 : 0
            for slot, index in journal.toSlice()[first to]
            {
                Swag.require(slot == (index % Moved * 257) % Slots)
            }

            wrapped = wrapped or cursor.serial / capacity != end.serial / capacity
        }
        else
        {
            Swag.require(visits > capacity and journal.isEmpty())
        }
    }

    Swag.require(wrapped)
}

// A large scattered journal can follow slot order in the CPU draw tables while other readers
// still see the original sequence. A newly appended slot is prepared by the growth path.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var table:  DrawTable
    defer table.release(gpu)
    const Slots = 131072_u32
    const Edits = 8192_u32
    let scene = rowScene(0)
    var world: RenderWorld
    world.extract(ref scene)
    var instances: Array!{InstanceHandle}
    instances.reserve(Slots)
    let identity = Matrix4x4.createIdentity()
    for _ in Slots
    {
        instances.add(world.add(0, identity))
    }

    expect table.upload(gpu, ref world, clusters: true)
    let before = world.changeCursor()
    for index in Edits
    {
        let slot = (cast(u32, index) * 9973) % Slots
        world.setTransform(instances[slot], Matrix4x4.createTranslation({cast(f32, slot), 1, 0}))
    }

    let added = world.add(0, Matrix4x4.createTranslation({0, 2, 0}))
    Swag.require(added.slot == Slots)
    expect table.upload(gpu, ref world, clusters: true)
    Swag.require(table.cursor == world.changeCursor() and table.changes.count == Edits)
    Swag.require(Slice.isSorted(table.changes.toSlice()))
    Swag.require(table.records.count == Slots + 1 and table.cullRecords.count == Slots + 1)

    var journal: Array!{u32}
    Swag.require(world.changedSlots(before, ref journal) and journal.count == Edits + 1)
    for slot, index in journal
    {
        Swag.require(slot == (index == Edits ? Slots : (cast(u32, index) * 9973) % Slots))
        let draw = matrixOf(table.records[slot].model)
        Swag.require(draw.transformPoint({}) == world.transforms[slot].transformPoint({}))
        let cull = CullRecord.of(ref world, slot)
        Swag.require(Memory.bytesEqual(ref table.cullRecords[slot], ref cull))
    }
}

// A busy producer keeps only the two queued frames. The camera, nested
// trail points and other view data still belong to the received world.
#test
{
    let scene = rowScene(8)
    var source, mirror: RenderWorld
    source.extract(ref scene)
    let identity = Matrix4x4.createIdentity()
    let old = source.add(0, identity)
    let moving = source.instanceOf(1)
    let light = source.addLight(Light{range: 2}, identity)
    var material = Material{roughness: 0.25}
    Swag.require(source.placeMaterial(0, ref material, 0))
    var handoff: WorldHandoff
    var frame: WorldFrameSnapshot
    var camera = RenderCamera{effectsDistance: 20}
    var timing = RenderViewTiming{simulationSeconds: 0.125}
    var water: [1] WaterSurface = [{elevation: 2}]
    var sprites: [1] ParticleSprite = [{radius: 3}]
    var volumes: [1] ParticleVolume = [{density: 4}]
    var points: [2] ParticleTrailPoint = [{position: {5, 0, 0}}, {position: {6, 0, 0}}]
    var trails: [2] ParticleTrailStrip = [{points: points[0 until 1]}, {points: points[1 until 2]}]
    var textures: [1] ViewTexture = [{material: 7}]
    var wetness: [1] SurfaceWetnessField = [{elevation: 8}]
    var views: [2] RenderView = [{explicitCamera: ref camera, timing: ref timing, waterBodies: water,
                                  particles: sprites, particleVolumes: volumes, particleTrails: trails,
                                  textures: textures, wetnessFields: wetness},
                                 {camera: {distance: 9}}]

    Swag.require(handoff.publishFrame(ref source, views, 0, originRevision: 10))
    camera.effectsDistance = 21
    timing.simulationSeconds = 0.25
    Swag.require(handoff.publishFrame(ref source, views, 1, originRevision: 10), "a camera-only tick was not published")
    let atTickOne = source
    source.remove(old)
    let reused = source.add(0, identity)
    Swag.require(reused.slot == old.slot and reused.generation != old.generation)
    source.setLight(light, Light{range: 4})
    material.roughness = 0.5
    Swag.require(source.placeMaterial(0, ref material, 0))

    camera.effectsDistance = 22
    timing.simulationSeconds = 0.5
    water[0].elevation = 12
    sprites[0].radius = 13
    volumes[0].density = 14
    points[0].position.x = 15
    points[1].position.x = 16
    textures[0].material = 17
    wetness[0].elevation = 18
    views[1].camera.distance = 19

    let writeSlot = handoff.writer
    let viewCapacity = handoff.packets[writeSlot].frame.records.capacity
    for index in source.changeRing.count
    {
        source.setTransform(moving, Matrix4x4.createTranslation({0, cast(f32, index + 1), 0}))
        Swag.require(not handoff.publishFrame(ref source, views, 2, originRevision: 11))
    }

    let stalled = ref handoff.packets[writeSlot].frame
    Swag.require(not stalled.hasFrame() and stalled.records.capacity == viewCapacity, "a rejected publication copied its views")
    Swag.require(stalled.originRevision() == 0)
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 2)
    requireMirror(ref mirror, ref atTickOne)
    Swag.require(frame.hasFrame() and frame.simulationTick() == 1 and mirror.contains(old) and not mirror.contains(reused))
    Swag.require(frame.originRevision() == 10)
    Swag.require(mirror.lights.records[light.slot].range == 2 and mirror.materials[0].value.roughness == 0.25)
    let delivered = frame.views()
    Swag.require(delivered.count == 2 and delivered[1].camera.distance == 9)
    Swag.require((unwrap delivered[0].explicitCamera).effectsDistance == 21)
    Swag.require((unwrap delivered[0].timing).simulationSeconds == 0.25)
    Swag.require(delivered[0].waterBodies[0].elevation == 2 and delivered[0].particles[0].radius == 3)
    Swag.require(delivered[0].particleVolumes[0].density == 4 and delivered[0].textures[0].material == 7)
    Swag.require(delivered[0].particleTrails[0].points[0].position.x == 5)
    Swag.require(delivered[0].particleTrails[1].points[0].position.x == 6 and delivered[0].wetnessFields[0].elevation == 8)

    let writing = handoff.writer
    Swag.require(handoff.publishFrame(ref source, views, 2, originRevision: 11))
    Swag.require(handoff.packets[writing].full, "the world changed beyond its retained log")
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 1)
    requireMirror(ref mirror, ref source)
    Swag.require(frame.simulationTick() == 2 and not mirror.contains(old) and mirror.contains(reused))
    Swag.require(frame.originRevision() == 11)
    Swag.require(mirror.lights.records[light.slot].range == 4 and mirror.materials[0].value.roughness == 0.5)
    Swag.require((unwrap frame.views()[0].explicitCamera).effectsDistance == 22 and frame.views()[1].camera.distance == 19)
    Swag.require(frame.views()[0].particleTrails[1].points[0].position.x == 16)
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 0 and frame.simulationTick() == 2)
    Swag.require(frame.originRevision() == 11)

    // A relay that only transfers worlds still forwards a changed origin on its own.
    var relay: WorldHandoff
    var relayed: RenderWorld
    Swag.require(relay.publish(ref mirror) and relay.receive(ref relayed) == 1 and relayed.originRevision == 11)
    Swag.require(handoff.publishFrame(ref source, views, 3, originRevision: 12))
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 1 and frame.originRevision() == 12)
    let nextRelay = relay.writer
    Swag.require(relay.publish(ref mirror))
    Swag.require(not relay.packets[nextRelay].full and relay.packets[nextRelay].records.isEmpty())
    Swag.require(relay.receive(ref relayed) == 1 and relayed.originRevision == 12)
    requireMirror(ref relayed, ref source)

    var relayFrame: WorldFrameSnapshot
    Swag.require(relay.publishFrame(ref mirror, views, 4))
    Swag.require(relay.receiveFrame(ref relayed, ref relayFrame) == 1)
    Swag.require(relayFrame.originRevision() == 12 and relayed.originRevision == 12,
                 "a paired relay lost the origin of its synchronized source")
    Swag.require(relayFrame.simulationTick() == 4 and relayFrame.views()[1].camera.distance == 19)

    let explicitSlot = relay.writer
    Swag.require(relay.publishFrame(ref mirror, views, 5, originRevision: 0))
    let ready = Swag.atomicLoad(ref relay.states[explicitSlot])
    Swag.require(relay.receiveFrame(ref relayed, ref relayFrame) == 1)
    Swag.require(relayFrame.originRevision() == 0 and relayed.originRevision == 0)

    let finalSerial = relay.published
    var run = FinalPublication{deliver: func|ref relay, ref mirror, ref views|()->WorldDelivery
                               => relay.deliverFrame(ref mirror, views, 6)}
    var writer: Threading.Thread
    expect writer.init(ref deliverWorld, ref run)
    expect writer.start()
    defer
    {
        if writer.isValid()
        {
            relay.cancelDelivery()
            writer.wait()
        }
    }

    waitForWorldPacket(ref relay, ready, finalSerial)
    Swag.require(relay.receiveFrame(ref relayed, ref relayFrame) == 1)
    Swag.require(expect writer.waitFor(5_s))
    Swag.require(run.outcome == .Received and relayFrame.simulationTick() == 6)
    Swag.require(relayFrame.originRevision() == 12 and relayed.originRevision == 12)

    // World-only callers keep their original idle behavior. A later world-only
    // change clears the old frame instead of pairing its camera with new placements.
    Swag.require(handoff.publish(ref source) and handoff.receiveFrame(ref mirror, ref frame) == 0)
    source.setTransform(reused, Matrix4x4.createTranslation({1, 0, 0}))
    Swag.require(handoff.publish(ref source))
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 1 and not frame.hasFrame() and frame.views().count == 0)
    Swag.require(frame.originRevision() == 0 and mirror.originRevision == 0)
    requireMirror(ref mirror, ref source)

    Swag.require(handoff.publishFrame(ref source, [], 0))
    Swag.require(handoff.receiveFrame(ref mirror, ref frame) == 1 and frame.hasFrame())
    Swag.require(frame.simulationTick() == 0 and frame.originRevision() == 0 and frame.views().count == 0)
}

// Sorted edits in a sparse world retain their journal, even when the tail is removed.
#test
{
    const Slots = 32768_u32
    let scene = rowScene(0)
    var source, mirror, frame: RenderWorld
    source.extract(ref scene)
    let identity = Matrix4x4.createIdentity()
    let near     = source.add(0, identity)
    source.resizeSlots(Slots - 1)
    let far      = source.add(0, identity)
    let retained = source.referenceOf(far)
    Swag.require(near.slot == 0 and far.slot == Slots - 1 and source.instanceCount() == 2)

    var handoff, relay: WorldHandoff
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(relay.publish(ref mirror) and relay.receive(ref frame) == 1)
    let cursor = frame.changeCursor()

    source.setTransform(near, Matrix4x4.createTranslation({1, 0, 0}))
    source.setTransform(near, Matrix4x4.createTranslation({2, 0, 0}))
    source.setTransform(far, Matrix4x4.createTranslation({3, 0, 0}))
    source.setTransform(far, Matrix4x4.createTranslation({4, 0, 0}))
    let moved = handoff.writer
    Swag.require(handoff.publish(ref source) and handoff.captured.capacity == 0)
    let packet = ref handoff.packets[moved]
    Swag.require(not packet.full and packet.records.count == 2 and packet.records[0].slot == near.slot and packet.records[1].slot == far.slot)
    Swag.require(packet.log.toSlice() == [near.slot, near.slot, far.slot, far.slot])
    Swag.require(handoff.receive(ref mirror) == 1 and relay.publish(ref mirror) and relay.receive(ref frame) == 1)
    Swag.require(frame.resolveInstance(retained) == far)
    requireMirror(ref frame, ref source)

    source.setTransform(near, Matrix4x4.createTranslation({5, 0, 0}))
    source.remove(far)
    let removed = handoff.writer
    Swag.require(handoff.publish(ref source) and handoff.captured.capacity == 0)
    let tail = ref handoff.packets[removed]
    Swag.require(not tail.full and tail.records.count == 1 and tail.records[0].slot == near.slot)
    Swag.require(tail.log.toSlice() == [near.slot, far.slot])
    Swag.require(handoff.receive(ref mirror) == 1 and relay.publish(ref mirror) and relay.receive(ref frame) == 1)
    Swag.require(not frame.resolveInstance(retained).isValid() and frame.slotCount() == 1)
    requireMirror(ref frame, ref source)
    var journal: Array!{u32}
    Swag.require(frame.changedSlots(cursor, ref journal) and journal.toSlice() == [near.slot, near.slot, far.slot, far.slot, near.slot, far.slot])
}

// The dense slot scan preserves packet order when it alternates with sparse updates.
#test
{
    const Slots = 32768_u32
    let scene = rowScene(0)
    var source, mirror: RenderWorld
    source.extract(ref scene)
    let identity = Matrix4x4.createIdentity()
    discard source.addDeformed(0, identity, jointCount: 0, weightCount: 1)
    discard source.addDeformed(0, identity, jointCount: 0, weightCount: 1)
    for _ in Slots - 2
    {
        discard source.add(0, identity)
    }

    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    for count, frame in [2048_u32, 2, 2048]
    {
        let value = cast(f32, 3 * frame + 1)
        for index in count
        {
            let slot     = count - 1 - cast(u32, index)
            let instance = InstanceHandle{slot, source.generations[slot]}
            source.setTransform(instance, Matrix4x4.createTranslation({value, cast(f32, index), 0}))
            if slot < 2
            {
                source.setMorphWeights(instance, [value + cast(f32, slot)])
            }
            else
            {
                source.logChange(slot)
            }
        }

        let writing = handoff.writer
        Swag.require(handoff.publish(ref source))
        let packet = ref handoff.packets[writing]
        Swag.require(not packet.full and packet.records.count == count and packet.log.count == count * 2)
        for ref record, index in packet.records
        {
            Swag.require(record.slot == count - 1 - index)
            Swag.require(packet.log[index * 2] == record.slot and packet.log[index * 2 + 1] == record.slot)
        }

        Swag.require(packet.deformation.count == 2)
        Swag.require(packet.deformation[0].x == value + 1 and packet.deformation[1].x == value)
        Swag.require(handoff.receive(ref mirror) == 1)
        requireMirror(ref mirror, ref source)
        Swag.require(mirror.deformation[mirror.deformFirst[1]].x == value + 1)
        Swag.require(mirror.deformation[mirror.deformFirst[0]].x == value)
    }
}

#test
{
    var scene = Scene{environmentIntensity: 2, drawAtmosphere: true}
    var sampler = AnimationSampler{components: 1}
    sampler.times.add([0_f32, 1_f32])
    sampler.values.add([2_f32, 0_f32])
    var clip: Animation
    clip.samplers.add(#move sampler)
    clip.channels.add({path: .EnvironmentIntensity, target: 0, sampler: 0})
    scene.animations.add(#move clip)

    var source, mirror: RenderWorld
    source.extract(ref scene)
    let rig = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.bind(ref source)
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(mirror.environmentIntensity == 2 and mirror.drawAtmosphere)

    // An environment-only pose must publish even though no direct light or node moved.
    pose.players.add({clip: 0, time: 0.75, weight: 0.5})
    pose.evaluate(ref source)
    Swag.require(pose.environmentIntensity() == 1.25)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(mirror.environmentIntensity == 1.25)

    pose.players.clear()
    pose.evaluate(ref source)
    Swag.require(pose.environmentIntensity() == 2)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(mirror.environmentIntensity == 2 and mirror.drawAtmosphere)
}

// View's render-only mirrors keep slot and ray identity, but not the producer's node pose work.
#test
{
    var scene = rowScene(64)
    var source, publicMirror, mirror, frame: RenderWorld
    source.extract(ref scene)
    Swag.require(source.nodeWorlds.count == scene.nodes.count and source.nodeParents.count == scene.nodes.count)
    let deformed = source.addDeformed(0, Matrix4x4.createIdentity(), jointCount: 2, weightCount: 4)
    source.setMorphWeights(deformed, [0.25_f32])

    var publicHandoff, handoff, relay: WorldHandoff
    Swag.require(publicHandoff.publish(ref source) and publicHandoff.receive(ref publicMirror) == 1)
    Swag.require(publicMirror.nodeWorlds.count == source.nodeWorlds.count and publicMirror.nodeParents.count == source.nodeParents.count)
    Swag.require(handoff.publish(ref source) and handoff.receiveForRender(ref mirror) == 1)
    requireMirror(ref mirror, ref source)
    Swag.require(mirror.nodeWorlds.capacity == 0 and mirror.nodeParents.capacity == 0 and mirror.nodeReached.capacity == 0 and
                 mirror.nodeShown.capacity == 0 and mirror.nodeRefreshes.capacity == 0)
    Swag.require(mirror.placementSources.toSlice() == source.placementSources.toSlice() and
                 mirror.placementNodes.toSlice() == source.placementNodes.toSlice() and
                 mirror.nodePlacements.toSlice() == source.nodePlacements.toSlice())
    Swag.require(relay.publish(ref mirror) and relay.receiveForRender(ref frame) == 1)
    requireMirror(ref frame, ref source)
    Swag.require(mirror.deformationData() == source.deformationData() and frame.deformationData() == source.deformationData())
    Swag.require(frame.placementSources.toSlice() == source.placementSources.toSlice() and
                 frame.placementNodes.toSlice() == source.placementNodes.toSlice() and
                 frame.nodePlacements.toSlice() == source.nodePlacements.toSlice())

    scene.nodes[5].translation.y = 3
    discard source.refresh(ref scene, [5_u32])
    source.setMorphWeights(deformed, [0.5_f32])
    Swag.require(handoff.publish(ref source) and handoff.receiveForRender(ref mirror) == 1)
    Swag.require(relay.publish(ref mirror) and relay.receiveForRender(ref frame) == 1)
    requireMirror(ref mirror, ref source)
    requireMirror(ref frame, ref source)
    Swag.require(mirror.deformationData() == source.deformationData() and frame.deformationData() == source.deformationData())
    Swag.require(source.nodeWorlds.count == scene.nodes.count)

    // Replacing the producer requires another full snapshot with the same render-only contract.
    source.extract(ref scene)
    Swag.require(handoff.publish(ref source) and handoff.receiveForRender(ref mirror) == 1)
    Swag.require(mirror.nodeWorlds.capacity == 0 and mirror.nodeParents.capacity == 0)
    requireMirror(ref mirror, ref source)
}
