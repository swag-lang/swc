#global public

using Core, Core.Math

// The outcome of waiting for a [[Prism.WorldHandoff]] to deliver its latest publication.
enum WorldDelivery
{
    Received      // The reader applied the snapshot to its mirror.
    Cancelled     // Delivery was cancelled before receipt could be confirmed.
}

// A packet of a [[Prism.WorldHandoff]] that nobody holds.
private const PacketFree = 0_u32

// A published packet, which only the reader touches until it frees it.
private const PacketReady = 1_u32

// The packet the writer fills.
private const PacketWriting = 2_u32

private var g_HandoffOrigin: Swag.AtomicValue!{u64}

// Indicates that a slot record leaves the mirror's deformation data in place.
private const NoDeformationPayload = Swag.U32.Max

// What one instance slot holds, as a [[Prism.WorldHandoff]] carries it to another world.
internal struct SlotRecord
{
    transform:      Matrix4x4
    box:            WorldBox
    localBox:       WorldBox
    slot:           u32
    mesh:           u32
    generation:     u32
    deformFirst:    u32
    deformCapacity: u32
    jointCount:     u32
    jointSkin:      u32
    weightCount:    u32
    deformOffset:   u32 = NoDeformationPayload  // First element of the palette in the packet, when present.
    deformationSerial: u64                      // Change-log position after the palette's last edit.
    cellFade:       f32
    bakedIrradiance: u32   // Atlas binding plus one, or zero to clear the slot.
    mirrored:       bool
    singular:       bool
    moving:         bool
}

// The changes of a world that one hand-off carries: a whole copy to start from when the reader
// cannot follow the source's change log, or the latest records for its changed slots with the
// original log entries in order, so that the reader continues that log. The delta also carries
// any mesh bounds appended since the previous packet.
internal struct WorldChanges
{
    serial:            u64      // Order of the hand-off.
    frame:             WorldFrameSnapshot
    full:              bool     // Whether `world` holds a whole copy, applied before the records.
    world:             RenderWorld
    records:           Array!{SlotRecord}
    meshBoxes:         Array!{WorldBox}
    meshDisplacement:  Array!{f32}
    primitiveBoxes:    Array!{WorldBox}
    targetBoxes:       Array!{Bounds}
    meshFirst:         Array!{u32}
    targetFirst:       Array!{u32}
    deformation:       Array!{Vector4}     // Joint matrices and weights of the records, back to back.
    slotCount:         u64
    liveCount:         u64
    deformElements:    u64
    hasLights:         bool     // Whether this delta contains direct light edits.
    fullLights:        bool     // Whether the edits replace the complete direct light table.
    hasFog:            bool     // Whether this delta replaces the fog volumes.
    lights:            Array!{RenderLight}
    lightGenerations:  Array!{u32}
    lightCount:        u64
    lightSlotCount:    u64
    lightSlots:        Array!{u32}     // Slot of each light in a delta, in first edit order.
    lightLog:          Array!{u32}     // The ordered entries, including repeated edits.
    lightLogFirst:     u64
    fogVolumes:        WorldFogVolumes
    drawAtmosphere:    bool
    environmentIntensity: f32
    windField:         WindField
    windSeconds:       f64
    windOriginX:       f64
    windOriginZ:       f64
    windRevision:      u64
    meshWind:          Array!{Vector4}
    meshWindRevision:  u64
    windMeshes:        u32
    materials:         Array!{WorldMaterial}
    materialRevision:  u64
    placementRevision: u64     // Revisions of the source once the packet is applied.
    originRevision:    u64     // Coordinate origin in which the packet places its world.
    depthRevision:     u64
    instancesRevision: u64
    lightingRevision:  u64
    fogRevision:       u64
    lifetime:          u64             // World lifetime shared by the source and all of its mirrors.
    logOrigin:         u64             // Change log of the source the entries belong to.
    logStart:          u64             // First serial the log of `world` answers for, when `full`.
    logFirst:          u64             // Serial of the first of `log`.
    log:               Array!{u32}     // Entries of the source's log from `logFirst`, in order.
}

internal impl WorldChanges
{
    // Forgets what the packet holds, keeping its storage.
    mtd reset()
    {
        .full      = false
        .hasLights = false
        .frame.reset()
        .records.clear()
        .meshBoxes.clear()
        .meshDisplacement.clear()
        .primitiveBoxes.clear()
        .targetBoxes.clear()
        .meshFirst.clear()
        .targetFirst.clear()
        .deformation.clear()
        .lights.clear()
        .lightGenerations.clear()
        .lightSlots.clear()
        .lightLog.clear()
        .log.clear()
    }

    // Takes the new bounds and offsets. The mirror's old sentinel is the first offset
    // of the append, so only the offsets that follow it travel in the packet.
    mtd addCatalog(source: *const RenderWorld, first: u64)
    {
        .meshBoxes.add(source.meshBoxes.toSlice()[first until source.meshBoxes.count])
        .meshDisplacement.add(source.meshDisplacement.toSlice()[first until source.meshDisplacement.count])
        .primitiveBoxes.add(source.primitiveBoxes.toSlice()[source.meshFirst[first] until source.primitiveBoxes.count])
        .targetBoxes.add(source.targetBoxes.toSlice()[source.targetFirst[first] until source.targetBoxes.count])
        .meshFirst.add(source.meshFirst.toSlice()[first + 1 until source.meshFirst.count])
        .targetFirst.add(source.targetFirst.toSlice()[first + 1 until source.targetFirst.count])
    }

    #[Swag.Inline]
    func readSlot(source: *const RenderWorld, slot: u32)->SlotRecord
    {
        return SlotRecord{transform: source.transforms[slot], box: source.boxes[slot],
                          localBox: source.localBox(slot), slot: slot, mesh: source.meshes[slot], generation: source.generations[slot],
                          deformFirst: source.deformFirst[slot], deformCapacity: source.deformCapacity[slot],
                          jointCount: source.jointCounts[slot], jointSkin: source.jointSkins[slot], weightCount: source.weightCounts[slot],
                          mirrored: source.mirrored[slot], singular: source.singular[slot],
                          moving: source.moving[slot], cellFade: source.cellFades[slot],
                          bakedIrradiance: source.bakedIrradianceOf(slot)}
    }

    #[Swag.Inline]
    mtd appendPose(source: *const RenderWorld, record: *SlotRecord, since: u64)
        where ends .deformation
    {
        let slot     = record.slot
        let elements = record.jointCount * 3 + (record.weightCount + 3) / 4
        if record.mesh != NoMesh and elements
        {
            let palette = source.deformationSerials.tryFind(slot)
            if not palette or palette.value > since
            {
                record.deformOffset      = cast(u32, .deformation.count)
                record.deformationSerial = palette?.value orelse source.changeEnd
                .deformation.add(source.deformation[record.deformFirst until record.deformFirst + elements])
            }
        }
    }

    // Appends a slot and includes its palette if it changed.
    mtd addSlot(source: *const RenderWorld, slot: u32, since: u64)
        where ends .deformation
        where ends .records
    {
        var record = readSlot(source, slot)
        .appendPose(source, ref record, since)
        .records.add(record)
    }

    // Takes each edited light once, or takes a whole table when the reader missed the retained journal.
    mtd addLights(source: *const WorldLights, first: u64, captured: *HashSet!{u32}, marks: *BitArray)
    {
        .hasLights      = true
        .lightCount     = source.liveCount
        .lightSlotCount = source.records.count
        .fullLights     = not source.changesSince(first, ref .lightLog)
        if .fullLights
        {
            .lights.add(source.records.toSlice())
            .lightGenerations.add(source.generations.toSlice())
            .lightLogFirst = source.changeEnd
            return
        }

        .lightLogFirst = first
        // For dense edits, clear at most eight bitmap bytes per journal entry. Sparse edits
        // keep a set sized by the changed lights, even in a much larger table.
        let useBits = .lightLog.count >= 32 and .lightSlotCount <= .lightLog.count * 64
        if useBits
        {
            marks.resize(.lightSlotCount)
            marks.setAll(false)
        }
        else
        {
            captured.clear()
        }

        for slot in .lightLog
        {
            if useBits
            {
                if marks[slot]
                {
                    continue
                }

                marks[slot] = true
            }
            else
            {
                let count = captured.count
                discard captured.add(slot)
                if captured.count == count
                {
                    continue
                }
            }

            .lightSlots.add(slot)
            .lights.add(source.records[slot])
            .lightGenerations.add(source.generations[slot])
        }
    }

    // Records the counts and revisions, plus fog data when this delta replaces it.
    mtd addTotals(source: *const RenderWorld, fogChanged: bool)
    {
        .lifetime       = source.lifetime
        .slotCount      = source.slotCount()
        .liveCount      = source.liveCount
        .deformElements = source.deformation.count
        .hasFog         = fogChanged
        if .hasFog
        {
            .fogVolumes = source.fogVolumes
        }

        .drawAtmosphere = source.drawAtmosphere
        .environmentIntensity = source.environmentIntensity
        .windField    = source.windField
        .windSeconds  = source.windSeconds
        .windOriginX  = source.windOriginX
        .windOriginZ  = source.windOriginZ
        .windRevision = source.windRevision
        if .meshWindRevision != source.meshWindRevision or .full
        {
            .meshWind         = source.meshWind
            .meshWindRevision = source.meshWindRevision
            .windMeshes       = source.windMeshes
        }

        if .materialRevision != source.materialRevision
        {
            .materials.clear()
            .materials.add(source.materials.toSlice())
            .materialRevision = source.materialRevision
        }

        .placementRevision = source.placementRevision
        .depthRevision     = source.depthRevision
        .instancesRevision = source.instancesRevision
        .lightingRevision  = source.lightingRevision
        .fogRevision       = source.fogRevision
    }

    // Brings `target` to the state the packet describes, and its change log to the point of the
    // source's log the packet ends at.
    mtd apply(target: *RenderWorld, renderOnly = false)
    {
        if .full
        {
            // The copy keeps the ring of the source, whose entries stay valid under its log.
            deref target        = #move .world
            target.changeOrigin = .logOrigin
            target.changeStart  = .logStart
            if renderOnly
            {
                // The producer evaluates the hierarchy and deformation. Frame worlds only read
                // the resulting slots and palettes; their ray seeds still use the placement maps.
                target.nodeParents.free()
                target.nodeWorlds.free()
                target.nodeReached.free()
                target.nodeShown.free()
                target.nodeRefreshes.free()
            }
        }
        else if .meshBoxes.count
        {
            // New slots in this packet may already refer to the appended meshes.
            target.meshBoxes.add(.meshBoxes.toSlice())
            target.meshDisplacement.add(.meshDisplacement.toSlice())
            for reach in .meshDisplacement where reach >= 0
            {
                target.hasDisplacement = true
                break
            }
            target.primitiveBoxes.add(.primitiveBoxes.toSlice())
            target.targetBoxes.add(.targetBoxes.toSlice())
            target.meshFirst.add(.meshFirst.toSlice())
            target.targetFirst.add(.targetFirst.toSlice())
        }

        // Reusable ranges belong to the producer's allocator. A later delta can claim them.
        if not target.spareDeformation.isEmpty()
        {
            target.spareDeformation = {}
        }

        if target.deformation.count < .deformElements
        {
            target.deformation.resize(.deformElements)
        }

        // A delta can append many slots. Size the columns once before placing their records.
        if .slotCount > target.slotCount()
        {
            target.resizeSlots(.slotCount)
        }

        for record in .records
        {
            target.applySlot(record, .deformation.toSlice())
        }

        if .slotCount < target.slotCount() and (not target.irradianceSlots.isEmpty() or not target.deformationSerials.isEmpty() or not target.ownBoxes.isEmpty())
        {
            // The producer omits slot records for the removed suffix, but its log still names the slots.
            for slot in .log where slot >= .slotCount
            {
                target.updateBakedIrradiance(slot, 0)
                target.deformationSerials.remove(slot)
                target.ownBoxes.remove(slot)
            }
        }

        target.resizeSlots(.slotCount)
        target.lifetime  = .lifetime
        target.liveCount = .liveCount
        target.originRevision = .originRevision
        if .hasLights
        {
            let lights = ref target.lights
            if .fullLights
            {
                // Give the mirror the packet's table and leave its previous storage for reuse.
                swap(ref lights.records, ref .lights)
                swap(ref lights.generations, ref .lightGenerations)
            }
            else
            {
                lights.records.resize(.lightSlotCount)
                lights.generations.resize(.lightSlotCount)
                for slot, index in .lightSlots
                {
                    lights.records[slot]     = .lights[index]
                    lights.generations[slot] = .lightGenerations[index]
                }
            }

            lights.liveCount = .lightCount
            lights.continueChanges(.lightLogFirst, .lightLog.toSlice())
        }

        if .hasFog
        {
            target.fogVolumes = #move .fogVolumes
        }

        target.drawAtmosphere = .drawAtmosphere
        target.environmentIntensity = .environmentIntensity
        target.windField        = .windField
        target.windSeconds      = .windSeconds
        target.windOriginX      = .windOriginX
        target.windOriginZ      = .windOriginZ
        target.windRevision     = .windRevision
        if target.meshWindRevision != .meshWindRevision
        {
            target.meshWind         = .meshWind
            target.meshWindRevision = .meshWindRevision
            target.windMeshes       = .windMeshes
        }

        if target.materialRevision != .materialRevision
        {
            target.materials.clear()
            target.materials.add(.materials.toSlice())
            target.materialRevision = .materialRevision
        }

        target.placementRevision = .placementRevision
        target.depthRevision     = .depthRevision
        target.instancesRevision = .instancesRevision
        target.lightingRevision  = .lightingRevision
        target.fogRevision       = .fogRevision
        target.continueChanges(.logOrigin, .logFirst, .log.toSlice())
    }
}

internal impl RenderWorld
{
    // Sizes the live slot arrays. Generations and palette reservations never shrink.
    // With `writeNewSlots`, the caller writes every new mesh, transform and box before
    // any world reader runs. The other columns keep their normal initialization.
    mtd resizeSlots(count: u64, writeNewSlots = false)
    {
        func resizeColumn!{T}(column: *Array!{T}, count: u64, writeNewSlots: bool)
        {
            if writeNewSlots and count > column.count
            {
                #[Swag.Trusted("the placement publisher writes the new entries before readers can see them")]
                {
                    column.resizeUninitialized(count)
                }
            }
            else
            {
                column.resize(count)
            }
        }

        if count == .meshes.count
        {
            return
        }

        if count > .meshes.count and not writeNewSlots
        {
            let first = .meshes.count
            .meshes.resize(count)
            for slot in first until count
            {
                .meshes[slot] = NoMesh
            }
        }
        else
        {
            resizeColumn(ref .meshes, count, writeNewSlots)
        }

        resizeColumn(ref .transforms, count, writeNewSlots)
        resizeColumn(ref .boxes, count, writeNewSlots)
        .mirrored.resize(count)
        .singular.resize(count)
        .moving.resize(count)
        .cellFades.resize(count)
        if .deformFirst.count < count
        {
            .deformFirst.resize(count)
            .deformCapacity.resize(count)
        }

        .jointCounts.resize(count)
        .jointSkins.resize(count)
        .weightCounts.resize(count)
        if .generations.count < count
        {
            .generations.resize(count)
        }

        .reserveChanges()
    }

    // Sets slot `record.slot` to what `record` holds, with its deformation from `deformation`.
    mtd applySlot(record: SlotRecord, deformation: [..] const Vector4)
    {
        let slot = record.slot
        Swag.assert(slot < .meshes.count)

        .transforms[slot]     = record.transform
        .boxes[slot]          = record.box
        .meshes[slot]         = record.mesh
        .generations[slot]    = record.generation
        .mirrored[slot]       = record.mirrored
        .singular[slot]       = record.singular
        .moving[slot]         = record.moving
        .cellFades[slot]      = record.cellFade
        .deformFirst[slot]    = record.deformFirst
        .deformCapacity[slot] = record.deformCapacity
        .jointCounts[slot]    = record.jointCount
        .jointSkins[slot]     = record.jointSkin
        .weightCounts[slot]   = record.weightCount
        .updateBakedIrradiance(slot, record.bakedIrradiance)

        // The mirror compares with its own copy of the mesh box, which can be older than the source's.
        let deforms = record.jointCount != 0 or record.weightCount != 0
        if record.mesh != NoMesh and (deforms or record.localBox != .meshBoxes[record.mesh])
        {
            .ownBoxes[slot] = record.localBox
        }
        else if not .ownBoxes.isEmpty()
        {
            .ownBoxes.remove(slot)
        }

        if record.deformOffset != NoDeformationPayload
        {
            let elements = record.jointCount * 3 + (record.weightCount + 3) / 4
            for element in elements
            {
                .deformation[record.deformFirst + element] = deformation[record.deformOffset + element]
            }

            .deformationSerials[slot] = record.deformationSerial
        }
        else if record.mesh == NoMesh or not .isDeformed(slot)
        {
            if not .deformationSerials.isEmpty()
            {
                .deformationSerials.remove(slot)
            }
        }
    }

    // Continues, in the log of this world, the log `origin` of the world it mirrors: `entries`
    // are the entries of that log from serial `first`, whose slots this world now holds as the
    // source does. A cursor on the source's log, or on another mirror of the same source, then
    // reads this world's log as well, so that a reader alternating between mirrors follows the
    // changes instead of comparing every slot.
    //
    // When the entries do not follow the ones this world holds, its log answers from `first` on.
    mtd continueChanges(origin: u64, first: u64, entries: [..] const u32)
        where ends .changeRing
    {
        .reserveChanges()
        let end = first + entries.count
        if .changeOrigin != origin or .changeEnd != first
        {
            .changeOrigin = origin
            .changeStart  = first
        }

        // The source's ring holds more than this one: the log answers only for what fits.
        let capacity = cast(u64, .changeRing.count)
        if entries.count > capacity
        {
            .changeStart = end
            .changeEnd   = end
            return
        }

        if entries.count
        {
            let offset = first & (capacity - 1)
            let tail   = Math.min(entries.count, capacity - offset)
            Memory.copy(ref .changeRing[offset], ref entries[0], tail * #sizeof(u32))
            if entries.count > tail
            {
                Memory.copy(ref .changeRing[0], ref entries[tail], (entries.count - tail) * #sizeof(u32))
            }
        }

        .changeEnd = end
        if end - .changeStart > capacity
        {
            .changeStart = end - capacity
        }
    }
}

// Carries changes of a [[Prism.RenderWorld]] to a render thread without a lock.
//
// The thread that updates the source world calls [[Prism.WorldHandoff.publish]] between frames.
// The render thread calls [[Prism.WorldHandoff.receive]] before drawing its mirror. The hand-off
// copies appended mesh bounds and the current state of slots named in the source's change log.
// The first hand-off and any hand-off that can no longer follow that log carry a whole copy.
// A delta carries light and fog tables when their revision changes, along with animated material state.
//
// Each hand-off has one producer and one reader. To publish from the same world to readers
// at different cadences, give each reader its own hand-off. The producer can publish to the
// other readers while one queue is full. After that reader drains its queue, retry with the
// current world and its matching view inputs and origin.
//
// Three packets circulate. The writer collects changes when a packet is free, while the reader
// applies published packets in order. When the reader holds both available packets, a later
// publish collects the changes still needed by the mirror. Edit and query node placements on
// the source world.
#[Swag.Opaque, Swag.NoCopy]
struct WorldHandoff
{
    packets:          [3] WorldChanges
    states:           [3] u32 = [PacketWriting, PacketFree, PacketFree]     // Read and written atomically.
    writer:           u32               // Packet the writer fills.
    origin:           u64               // Identity assigned by the writer at its first publication.
    published:        u64               // Next serial the writer publishes.
    consumed:         u64               // Next serial the reader takes from the queue.
    received:         u64               // Atomic counter one past the last applied serial.
    snapshotRequested: u32              // Atomic flag raised by a reader that needs a whole snapshot.
    waitingForSnapshot: bool            // The reader has asked for a snapshot it has yet to apply.
    deliveryMutex:    Swag.Mutex
    deliveryWake:     Swag.Condition
    deliveryEpoch:    u64               // Cancellation sequence guarded by deliveryMutex.
    deliveryCancelled: bool
    deliveryWaiting:  u32               // Whether the writer is awaiting delivery; accessed atomically.
    revision:         u64               // Placement revision of the source at the last publish.
    sourceOriginRevision: u64           // Origin revision stored in the source at the last publish.
    lightingRevision: u64               // Direct lights of the source at the last publish.
    lightEnd:         u64               // Next direct light edit after the last publish.
    lifetime:         u64               // Lifetime of the source at the last publish.
    fogRevision:      u64               // Fog volumes of the source at the last publish.
    materialRevision: u64               // Animated materials of the source at the last publish.
    drawAtmosphere:   bool              // Whether the source shaded the visible sky at the last publish.
    environmentIntensity: f32           // Environment light of the source at the last publish.
    windRevision:     u64               // Field, origin and time of the source at the last publish.
    catalogMeshes:    u64               // Meshes included in the last publish.
    cursor:           ChangeCursor      // Where the writer read the source's change log up to.
    emptyTrimmed:     bool              // Empty-world storage was released after all queued packets retired.
    captured:         HashSet!{u32}     // Placement slots already recorded in the packet.
    captureMasks:     Array!{u64}      // Dense placement slots to read in slot order.
    captureOrder:     Array!{u64}      // Slot number and its index in first-edit order.
    capturedLights:   HashSet!{u32}     // Direct-light slots of a sparse delta.
    lightMarks:       BitArray         // Direct-light slots of a dense delta.
}

impl WorldHandoff
{
    // Collects the changes `source` went through since the last publish and hands them to the
    // reader, if one of its packets is free. Returns whether every change is now on its way;
    // false when the reader holds every other packet, in which case the changes go with a later
    // publish.
    //
    // Relaying a mirrored world also carries the coordinate-origin revision applied to it.
    // Call it on the thread that changes `source`, while nothing else changes it.
    mtd publish(source: *const RenderWorld)->bool
    {
        return .publishPacket(source, [], 0, 0, captureViews: false)
    }

    // Publishes one world and its view inputs at the supplied simulation tick.
    //
    // Call it on the producer thread between world edits. A view change can be
    // published while the world is stationary. Returns false when both packets
    // are occupied, without retaining the supplied inputs.
    //
    // This carries the origin revision already applied to `source`, or zero when it has none.
    // After a coordinate origin change, pass the new revision explicitly with the world and
    // views expressed in that origin.
    //
    // The producer may reuse its view, camera, clock and list storage after this
    // returns. Keep overlay objects and GPU particle systems in their published
    // state until the reader discards the frame or finishes its render call.
    // Keep device resources available and their input data stable until the
    // frame is discarded or its issued [[Prism.ViewSubmission]] tickets complete.
    // Include resources named by water and wetness inputs and sampled targets.
    mtd publishFrame(source: *const RenderWorld, views: [..] const RenderView, tick: u64)->bool
        => .publishFrame(source, views, tick, source.originRevision)

    // Publishes one world and its view inputs at `tick` with an explicit origin revision.
    //
    // Express the world and views in the supplied origin. Pass zero to leave the revision
    // unspecified. The producer thread, return value and input lifetimes follow
    // [[Prism.WorldHandoff.publishFrame]].
    mtd publishFrame(source: *const RenderWorld, views: [..] const RenderView, tick: u64, originRevision: u64)->bool
        => .publishPacket(source, views, tick, originRevision, captureViews: true)

    #[Swag.Inline]
    private mtd captureSlotChanges(packet: *WorldChanges, source: *const RenderWorld)
    {
        let slots = source.slotCount()
        let since = .cursor.serial
        let edits = packet.log.toSlice()
        let words = (slots + 63) / 64
        let dense = slots >= 32768 and edits.count >= Math.max(4096, words)
        // Check order for short journals and for the dense path that already needs the decision.
        if (edits.count <= 8 or dense) and slotEditsInOrder(edits)
        {
            // Repeated entries are adjacent. Removed tail slots still belong to the journal.
            var previous = Swag.U32.Max
            for slot in edits where slot != previous
            {
                if slot >= slots
                {
                    break
                }

                packet.addSlot(source, slot, since)
                previous = slot
            }

            return
        }

        if dense
        {
            .captureSlotsInOrder(packet, source, slots, words, since)
            return
        }

        .captured.clear()
        for slot in edits where slot < slots
        {
            let count = .captured.count
            discard .captured.add(slot)
            if .captured.count != count
            {
                packet.addSlot(source, slot, since)
            }
        }
    }

    #[Swag.Inline]
    private func slotEditsInOrder(edits: [..] const u32)->bool
    {
        var previous = 0_u32
        for slot in edits
        {
            if slot < previous
            {
                return false
            }

            previous = slot
        }

        return true
    }

    // Reads a dense, scattered delta in slot order, then assembles its palettes in first-edit order.
    private mtd captureSlotsInOrder(packet: *WorldChanges, source: *const RenderWorld, slots, words, since: u64)
    {
        .captureMasks.resizeUninitialized(words)
        Slice.fill(.captureMasks.toSlice(), 0_u64)
        .captureOrder.clear()
        for slot in packet.log where slot < slots
        {
            let marks = ref .captureMasks[slot >> 6]
            let bit   = 1_u64 << (slot & 63)
            if not (deref marks & bit)
            {
                deref marks |= bit

                // The high bits order the reads by slot. The low bits place the record in packet order.
                .captureOrder.add((cast(u64, slot) << 32) | .captureOrder.count)
            }
        }

        .captureOrder.sort()
        packet.records.resize(.captureOrder.count)
        for key in .captureOrder
        {
            let slot  = cast(u32, key >> 32)
            let index = key & 0xFFFF_FFFF
            packet.records[index] = WorldChanges.readSlot(source, slot)
        }

        if not source.deformation.isEmpty()
        {
            for ref record in packet.records
            {
                packet.appendPose(source, record, since)
            }
        }
    }

    private mtd publishPacket(source: *const RenderWorld, views: [..] const RenderView, tick, originRevision: u64, captureViews: bool)->bool
    {
        if source.slotCount()
        {
            .emptyTrimmed = false
        }
        else if not .emptyTrimmed
        {
            .trimEmpty()
        }

        let cursor = source.changeCursor()
        if not captureViews and not Swag.atomicLoad(ref .snapshotRequested) and source.lifetime == .lifetime and
           cursor.origin == .cursor.origin and
           cursor.serial == .cursor.serial and
           source.meshBoxes.count == .catalogMeshes and
           source.placementRevision == .revision and
           source.originRevision == .sourceOriginRevision and
           source.lightingRevision == .lightingRevision and
           source.fogRevision == .fogRevision and
           source.materialRevision == .materialRevision and
           source.windRevision == .windRevision and
           source.environmentIntensity == .environmentIntensity and
           source.drawAtmosphere == .drawAtmosphere
        {
            return true
        }

        // The source ring can supply a bounded delta when the reader frees a packet.
        let next = .freePacket()

        if next == 3
        {
            return false
        }

        let needsSnapshot = not .origin or Swag.atomicLoad(ref .snapshotRequested) != 0
        if needsSnapshot
        {
            Swag.atomicStore(ref .snapshotRequested, 0)
            if not .origin
            {
                .origin = g_HandoffOrigin.add(1) + 1
            }
        }

        let packet = ref .packets[.writer]
        packet.logOrigin = cursor.origin
        if not needsSnapshot and source.lifetime == .lifetime and source.changedSlots(.cursor, ref packet.log)
        {
            packet.logFirst = .cursor.serial
            if source.meshBoxes.count > .catalogMeshes
            {
                packet.addCatalog(source, .catalogMeshes)
            }

            if packet.log.count
            {
                .captureSlotChanges(packet, source)
            }
        }
        else
        {
            packet.full     = true
            packet.world    = deref source
            packet.logStart = source.changeStart
            packet.logFirst = cursor.serial
        }

        // A whole snapshot already holds both tables. A delta follows the last published
        // revisions because the reader applies every queued packet in order.
        if not packet.full and source.lightingRevision != .lightingRevision
        {
            packet.addLights(ref source.lights, .lightEnd, ref .capturedLights, ref .lightMarks)
        }

        packet.addTotals(source, fogChanged: not packet.full and source.fogRevision != .fogRevision)
        packet.originRevision = captureViews ? originRevision : source.originRevision
        if captureViews
        {
            packet.frame.capture(tick, originRevision, views)
        }

        .cursor           = cursor
        .catalogMeshes    = source.meshBoxes.count
        .lifetime         = source.lifetime
        .lightEnd         = source.lights.changeEnd
        .revision         = source.placementRevision
        .sourceOriginRevision = source.originRevision
        .lightingRevision = source.lightingRevision
        .fogRevision      = source.fogRevision
        .materialRevision = source.materialRevision
        .drawAtmosphere = source.drawAtmosphere
        .environmentIntensity = source.environmentIntensity
        .windRevision     = source.windRevision
        packet.serial     = .published
        .published        += 1
        Swag.atomicStore(ref .states[.writer], PacketReady)
        .writer = next
        Swag.atomicStore(ref .states[next], PacketWriting)
        return true
    }

    // Only the writer and free packets are ours. A ready packet remains intact until the reader
    // resets it and publishes PacketFree. Retry on later publications while one is in flight.
    private mtd trimEmpty()
    {
        .captured.free()
        .captureMasks.free()
        .captureOrder.free()
        var waiting = false
        for index in .packets.count
        {
            if index != .writer and Swag.atomicLoad(ref .states[index]) != PacketFree
            {
                waiting = true
                continue
            }

            .packets[index].records.free()
            .packets[index].deformation.free()
        }

        .emptyTrimmed = not waiting
    }

    // Publishes `source` and waits until the reader has applied every packet up to that state.
    //
    // Use this on the producer thread when it is about to pause. The reader must continue on
    // another thread. Start scheduling its frames before waiting when the reader is a
    // [[Prism.View]]. Keep the source unchanged until this returns. A received state can be
    // rendered or presented later, through the reader's usual frame loop.
    mtd deliver(source: *const RenderWorld)->WorldDelivery
        => .deliverPacket(source, [], 0, 0, captureViews: false)

    // Publishes one world and its view inputs at `tick` and waits for the reader to apply them.
    //
    // Call this on the producer thread before pausing a simulation that publishes frames.
    // The reader must continue calling [[Prism.WorldHandoff.receiveFrame]] on another thread.
    // Keep `source`, `views` and their inputs unchanged until this call returns. After publication,
    // the borrowed objects and device resources follow the lifetime in [[Prism.WorldHandoff.publishFrame]].
    // The frame carries the origin revision already applied to `source`. The result confirms
    // receipt by the reader. The reader can render and present the frame later.
    mtd deliverFrame(source: *const RenderWorld, views: [..] const RenderView, tick: u64)->WorldDelivery
        => .deliverFrame(source, views, tick, source.originRevision)

    // Publishes a world and its view inputs at `tick` with an explicit origin revision and waits for receipt.
    //
    // Express the world and views in the supplied origin. Pass zero to leave the revision
    // unspecified. The producer and reader threads and the input lifetimes follow
    // [[Prism.WorldHandoff.deliverFrame]].
    mtd deliverFrame(source: *const RenderWorld, views: [..] const RenderView, tick: u64, originRevision: u64)->WorldDelivery
        => .deliverPacket(source, views, tick, originRevision, captureViews: true)

    private mtd deliverPacket(source: *const RenderWorld, views: [..] const RenderView, tick, originRevision: u64, captureViews: bool)->WorldDelivery
    {
        .deliveryMutex.lock()
        defer .deliveryMutex.unlock()
        if .deliveryCancelled
        {
            return .Cancelled
        }

        let epoch = .deliveryEpoch
        Swag.atomicStore(ref .deliveryWaiting, 1)
        defer Swag.atomicStore(ref .deliveryWaiting, 0)
        while epoch == .deliveryEpoch
        {
            // The reader must be able to apply and release packets during snapshot capture.
            .deliveryMutex.unlock()
            let posted = .publishPacket(source, views, tick, originRevision, captureViews)
            .deliveryMutex.lock()
            if posted
            {
                let wanted = .published
                while Swag.atomicLoad(ref .received) < wanted
                {
                    if epoch != .deliveryEpoch
                    {
                        return .Cancelled
                    }

                    // This packet could not extend the reader's mirror. Publish a baseline.
                    if Swag.atomicLoad(ref .snapshotRequested)
                    {
                        break
                    }

                    .deliveryWake.wait(ref .deliveryMutex)
                }

                if Swag.atomicLoad(ref .received) >= wanted
                {
                    return .Received
                }

                continue
            }

            if epoch == .deliveryEpoch and .freePacket() == 3
            {
                .deliveryWake.wait(ref .deliveryMutex)
            }
        }

        return .Cancelled
    }

    // Cancels the current delivery wait and subsequent waits until [[Prism.WorldHandoff.resumeDelivery]].
    //
    // Already published packets stay available to the reader.
    mtd cancelDelivery()
    {
        Sync.scopedLock(ref .deliveryMutex)
        .deliveryCancelled = true
        .deliveryEpoch     += 1
        .deliveryWake.wake()
    }

    // Allows delivery waits again. Attaching a [[Prism.View]] calls this automatically.
    mtd resumeDelivery()
    {
        Sync.scopedLock(ref .deliveryMutex)
        .deliveryCancelled = false
    }

    // Applies up to two published packets to `target` in publication order.
    //
    // Returns the number of packets applied. The target holds the state of the last applied
    // packet, and its change log names the slots that changed. A replacement mirror requests
    // a full snapshot from the producer. Until it arrives, deltas without a usable baseline
    // are discarded and the target keeps its last state.
    //
    // Call it on the thread that renders `target`, while nothing reads `target`.
    mtd receive(target: *RenderWorld)->u64
    {
        return .receivePackets(target, null)
    }

    // Applies published world packets and takes the newest packet's view inputs.
    //
    // Returns the number of applied packets. The mirror and snapshot stay current
    // when it returns zero. A world-only publication clears the frame inputs.
    // Call this on the render thread between render calls, reusing the snapshot
    // with its mirror. A replacement mirror requests a full snapshot as in
    // [[Prism.WorldHandoff.receive]]. The mirror and views describe the same simulation tick.
    mtd receiveFrame(target: *RenderWorld, frame: *WorldFrameSnapshot)->u64
    {
        return .receivePackets(target, frame)
    }

    // View's frame worlds never evaluate scene nodes. Keep placement maps for ray identity,
    // but release the producer-only node state after receiving a complete snapshot.
    internal mtd receiveForRender(target: *RenderWorld, simulationTick: maybe *SimulationTick = null)->u64
    {
        return .receivePackets(target, null, simulationTick, renderOnly: true)
    }

    private mtd receivePackets(target: *RenderWorld, frame: maybe *WorldFrameSnapshot,
                               simulationTick: maybe *SimulationTick = null, renderOnly = false)->u64
    {
        let first = .consumed
        var result: u64
        defer
        {
            let request = .consumed != 0 and not .waitingForSnapshot and not .hasBase(target, .consumed)
            if request
            {
                .waitingForSnapshot = true
                Swag.atomicStore(ref .snapshotRequested, 1)
            }

            if (request or .consumed != first) and Swag.atomicLoad(ref .deliveryWaiting)
            {
                Sync.scopedLock(ref .deliveryMutex)
                .deliveryWake.wake()
            }
        }

        // The producer can refill each slot we free. Bound this call by the number of slots
        // it can have ready at once, with one slot reserved for writing.
        for _ in .states.count - 1
        {
            let expected = .consumed
            var next = 3_u32
            for index in 3_u32 where Swag.atomicLoad(ref .states[index]) == PacketReady
            {
                // A flag read earlier in the scan may have missed the preceding publish.
                if .packets[index].serial == expected
                {
                    next = index
                    break
                }
            }

            if next == 3
            {
                return result
            }

            let packet = ref .packets[next]
            let applied = packet.full or .hasBase(target, expected)
            .consumed = expected + 1
            if applied
            {
                packet.apply(target, renderOnly)
                target.handoffOrigin = .origin
                target.handoffNext   = .consumed
                .waitingForSnapshot  = false
                if simulationTick
                {
                    deref simulationTick = {value: packet.frame.simulationTick(), known: packet.frame.hasFrame()}
                }

                if frame
                {
                    var previous = #move deref frame
                    deref frame = #move packet.frame
                    packet.frame = #move previous
                }

                result += 1
            }

            packet.reset()
            Swag.atomicStore(ref .states[next], PacketFree)
            if applied
            {
                Swag.atomicStore(ref .received, .consumed)
            }
        }

        return result
    }

    private mtd const hasBase(target: *const RenderWorld, expected: u64)->bool
        => target.handoffOrigin != 0 and target.handoffOrigin == .origin and target.handoffNext == expected

    // Returns the slot the writer can take next, or the end of the array when both slots are occupied.
    private mtd freePacket()->u32
    {
        var next = 0_u32
        while next < 3 and (next == .writer or Swag.atomicLoad(ref .states[next]) != PacketFree)
        {
            next += 1
        }
        return next
    }
}
