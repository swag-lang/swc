#global private

using Core, Core.Math

const LiveSlots = 128_u32
const Warmup    = 8_u32
const Samples   = 100_u32

struct WorldPeer
{
    world:   RenderWorld
    handoff: WorldHandoff
    packet:  u32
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

func replay(scene: *const Scene, slots, count: u32)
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
    for index in cases
    {
        let shape = reverse ? cases - index - 1 : index
        replay(ref scene, sizes[shape / counts.count], counts[shape % counts.count])
    }
}
