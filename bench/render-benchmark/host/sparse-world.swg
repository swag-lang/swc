#global private

using Core, Core.Math

const LiveSlots      = 128_u32
const Warmup         = 8_u32
const Samples        = 100_u32
const CadenceSamples = 128_u32
const ReaderPeriods: [4] u32 = [1, 2, 4, 8]

struct WorldPeer
{
    world:   RenderWorld
    handoff: WorldHandoff
    packet:  u32
}

struct ReaderState
{
    frame:        WorldFrameSnapshot
    published:    u32
    applied:      u32
    queued:       u64
}

struct ReplicationSample
{
    publish, receive: u64
    payload: u64
}

func slotBytes(world: *const RenderWorld, reserved: bool)->u64
{
    func bytes!{T}(column: *const Array!{T}, reserved: bool)->u64
        => (reserved ? column.capacity : column.count) * #sizeof(T)

    return bytes(ref world.meshes, reserved) + bytes(ref world.transforms, reserved) +
           bytes(ref world.normalMatrices, reserved) + bytes(ref world.boxes, reserved) +
           bytes(ref world.localBoxes, reserved) + bytes(ref world.generations, reserved) +
           bytes(ref world.mirrored, reserved) + bytes(ref world.singular, reserved) +
           bytes(ref world.moving, reserved) + bytes(ref world.cellFades, reserved) +
           bytes(ref world.deformFirst, reserved) + bytes(ref world.deformCapacity, reserved) +
           bytes(ref world.jointCounts, reserved) + bytes(ref world.jointSkins, reserved) +
           bytes(ref world.weightCounts, reserved) + bytes(ref world.changeRing, reserved)
}

func replicate(source: *const RenderWorld, peers: [..] WorldPeer, entries: [..] const u32, full: bool)->ReplicationSample
{
    var sample: ReplicationSample
    let start = Time.monotonicTicks()
    for ref peer in peers
    {
        peer.packet = peer.handoff.writer
        Swag.require(peer.handoff.publish(source))
    }

    sample.publish = Time.monotonicTicks() - start
    for ref peer in peers
    {
        let packet = ref peer.handoff.packets[peer.packet]
        Swag.require(packet.full == full)
        if full
        {
            sample.payload += slotBytes(ref packet.world, false)
        }
        else
        {
            Swag.require(packet.log.toSlice() == entries and packet.records.count == entries.count)
            for record, index in packet.records
            {
                Swag.require(record.slot == entries[index] and record.generation == source.generations[record.slot])
            }

            sample.payload += packet.records.count * #sizeof(SlotRecord) + packet.log.count * #sizeof(u32)
        }
    }

    let published = Time.monotonicTicks()
    for ref peer in peers
    {
        Swag.require(peer.handoff.receive(ref peer.world) == 1)
    }

    sample.receive = Time.monotonicTicks() - published
    return sample
}

func checkMirrors(source: *const RenderWorld, peers: [..] const WorldPeer, placements: [..] const InstanceHandle)
{
    let cursor = source.changeCursor()
    for ref peer in peers
    {
        Swag.require(peer.world.slotCount() == source.slotCount() and peer.world.instanceCount() == placements.count)
        Swag.require(peer.world.meshes[0] == NoMesh and peer.world.meshes[placements[0].slot - 1] == NoMesh)
        let mirrored = peer.world.changeCursor()
        Swag.require(mirrored.origin == cursor.origin and mirrored.serial == cursor.serial)
        for handle in placements
        {
            Swag.require(peer.world.contains(handle))
            let slot = handle.slot
            Swag.require(Memory.bytesEqual(ref peer.world.transforms[slot], ref source.transforms[slot]))
        }
    }
}

func editsThrough(tick: u32)->u64 => cast(u64, tick / 2) * LiveSlots + (tick + 1) / 2

func publishForReader(source: *const RenderWorld, peer: *WorldPeer, state: *ReaderState, tick: u32,
                      base: ChangeCursor, journal: *Array!{u32})->ReplicationSample
{
    let index = peer.handoff.writer
    let start = Time.monotonicTicks()
    let sent = peer.handoff.publishFrame(source, [], tick)
    var result = ReplicationSample{publish: Time.monotonicTicks() - start}
    Swag.require(sent == (state.queued < peer.handoff.packets.count - 1))
    if not sent
    {
        return result
    }

    let packet = ref peer.handoff.packets[index]
    let cursor = ChangeCursor{origin: base.origin, serial: base.serial + editsThrough(state.published)}
    journal.clear()
    Swag.require(source.changedSlots(cursor, journal))
    Swag.require(not packet.full and packet.log.toSlice() == journal.toSlice())
    let unique = journal.count == 1 ? 1 : LiveSlots
    Swag.require(packet.records.count == unique)
    for record in packet.records
    {
        Swag.require(record.generation == source.generations[record.slot])
        Swag.require(Memory.bytesEqual(ref record.transform, ref source.transforms[record.slot]))
    }

    state.published = tick
    state.queued    += 1
    result.payload   = packet.records.count * #sizeof(SlotRecord) + packet.log.count * #sizeof(u32)
    return result
}

func receiveReader(source: *const RenderWorld, peer: *WorldPeer, state: *ReaderState, placements: [..] const InstanceHandle,
                   base: ChangeCursor, journal, appliedLog: *Array!{u32})->struct {packets: u64, ticks: u64}
{
    let start = Time.monotonicTicks()
    let packets = peer.handoff.receiveFrame(ref peer.world, ref state.frame)
    let elapsed = Time.monotonicTicks() - start
    Swag.require(packets == state.queued and packets != 0)
    Swag.require(state.frame.hasFrame() and state.frame.simulationTick() == state.published)
    let cursor = ChangeCursor{origin: base.origin, serial: base.serial + editsThrough(state.applied)}
    journal.clear()
    appliedLog.clear()
    Swag.require(source.changedSlots(cursor, journal) and peer.world.changedSlots(cursor, appliedLog))
    let edits = editsThrough(state.published) - editsThrough(state.applied)
    Swag.require(appliedLog.toSlice() == journal.toSlice()[until edits])
    state.applied = state.published
    state.queued  = 0

    let applied = peer.world.changeCursor()
    Swag.require(applied.origin == cursor.origin and applied.serial == base.serial + editsThrough(state.applied))
    Swag.require(peer.world.slotCount() == source.slotCount() and peer.world.instanceCount() == placements.count)
    for handle, index in placements
    {
        let last = index == LiveSlots - 1 ? state.applied : state.applied & ~1_u32
        let y = last ? cast(f32, index) : 0
        let expected = Matrix4x4.createTranslation({cast(f32, last), y, 0})
        Swag.require(peer.world.contains(handle) and Memory.bytesEqual(ref expected, ref peer.world.transforms[handle.slot]))
    }

    return {packets, elapsed}
}

func replayCadence(source: *RenderWorld, peers: [..] WorldPeer, placements: [..] const InstanceHandle, slots: u32)
{
    var readers: [ReaderPeriods.count] ReaderState
    var journal, appliedLog: Array!{u32}
    let base  = source.changeCursor()
    let final = Warmup + CadenceSamples
    for tick in 1 until final + 1
    {
        let edits = tick & 1 ? 1_u32 : LiveSlots
        for index in edits
        {
            let item = edits == 1 ? LiveSlots - 1 : (index * 17) & (LiveSlots - 1)
            let transform = Matrix4x4.createTranslation({cast(f32, tick), cast(f32, item), 0})
            source.setTransform(placements[item], transform)
        }

        var published: [ReaderPeriods.count] ReplicationSample
        for ref peer, index in peers
        {
            published[index] = publishForReader(source, peer, ref readers[index], tick, base, ref journal)
        }

        for ref peer, index in peers
        {
            let period = ReaderPeriods[index]
            let state  = ref readers[index]
            let result = tick % period ? {0, 0} : receiveReader(source, peer, state, placements, base, ref journal, ref appliedLog)
            if tick > Warmup
            {
                Console.printf("sparse cadence % % % % % % % %\n", slots, period, tick, published[index].payload,
                               published[index].publish, result.packets, result.ticks, state.applied)
            }
        }
    }

    for ref peer, index in peers
    {
        let state = ref readers[index]
        Swag.require(not state.queued)
        if state.applied != final
        {
            let age = final - state.applied
            let delta = publishForReader(source, peer, state, final, base, ref journal)
            let receipt = receiveReader(source, peer, state, placements, base, ref journal, ref appliedLog)
            Swag.require(receipt.packets == 1 and state.applied == final)
            Console.printf("sparse recovery % % % % % %\n", slots, ReaderPeriods[index], age,
                           delta.payload, delta.publish, receipt.ticks)
        }
    }

    checkMirrors(source, peers, placements)
}

func replay(scene: *const Scene, slots, count: u32, cadence = false)
{
    var source: RenderWorld
    source.extract(scene)
    // Reserve the complete columns before appending the live suffix.
    source.resizeSlots(slots)
    source.resizeSlots(slots - LiveSlots)
    let identity = Matrix4x4.createIdentity()
    var placements: [LiveSlots] InstanceHandle
    for ref handle in placements
    {
        deref handle = source.add(0, identity)
    }

    var worlds: [4] WorldPeer
    let peers = worlds[until count]
    let cold  = replicate(ref source, peers, [], true)
    checkMirrors(ref source, peers, placements)
    var mirrorBytes: u64
    for ref peer in peers
    {
        mirrorBytes += slotBytes(ref peer.world, true)
    }

    Console.printf("sparse cold % % % % % % % %\n", slots, LiveSlots, count, slotBytes(ref source, true), mirrorBytes,
                   cold.payload, cold.publish, cold.receive)
    if cadence
    {
        replayCadence(ref source, peers, placements, slots)
        return
    }

    var journal, mirrored: Array!{u32}
    for frame in (Warmup + Samples) * 2
    {
        let tick = frame / 2
        let edits = frame & 1 ? LiveSlots : 1_u32
        let cursor = source.changeCursor()
        for index in edits
        {
            let item = edits == 1 ? LiveSlots - 1 : (index * 17) & (LiveSlots - 1)
            let transform = Matrix4x4.createTranslation({cast(f32, frame + 1), cast(f32, item), 0})
            source.setTransform(placements[item], transform)
        }

        journal.clear()
        Swag.require(source.changedSlots(cursor, ref journal) and journal.count == edits)
        let delta = replicate(ref source, peers, journal.toSlice(), false)
        checkMirrors(ref source, peers, placements)
        for ref peer in peers
        {
            mirrored.clear()
            Swag.require(peer.world.changedSlots(cursor, ref mirrored) and mirrored.toSlice() == journal.toSlice())
        }

        if tick >= Warmup
        {
            Console.printf("sparse delta % % % % % % %\n", slots, count, edits, tick - Warmup,
                           delta.payload, delta.publish, delta.receive)
        }
    }
}

#test
{
    var scene: Scene
    var mesh: Mesh
    var primitive: Primitive
    primitive.positions.add([Vector3{0, 0, 0}, {1, 0, 0}, {0, 1, 0}])
    primitive.indices.add([0_u32, 1, 2])
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)

    Console.printf("host clock %\n", Time.monotonicFrequency())
    let sizes: [2] u32 = [131072, 1000000]
    let counts: [3] u32 = [1, 2, 4]
    let cases = sizes.count * counts.count
    let reverse = Env.variable("PRISM_HOST_REPLAY_REVERSE") == "1"
    if Env.variable("PRISM_HOST_SPARSE_READER_CADENCE") == "1"
    {
        for index in sizes.count
        {
            let shape = reverse ? sizes.count - index - 1 : index
            replay(ref scene, sizes[shape], ReaderPeriods.count, cadence: true)
        }
        return
    }

    for index in cases
    {
        let shape = reverse ? cases - index - 1 : index
        replay(ref scene, sizes[shape / counts.count], counts[shape % counts.count])
    }
}
