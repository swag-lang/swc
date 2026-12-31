#global internal

using Core, Core.Math, Swag

internal impl RayScene
{
    private const PlacementBlockRows = 128_u64

    // All probe views share these tables. Recompute only the instance blocks touched by sparse
    // placement edits. Seeding each block's digest with its index keeps the combined hash
    // sensitive to block order.
    mtd probePlacementHash()->u64
    {
        if not .placementHashKnown or .placementHashGeometry != .revision
        {
            if not .placementMaterialsKnown
            {
                let materials = .materials.toSlice()
                let bytes = Swag.makeSlice(cast([*] const u8, materials.buffer), materials.count * #sizeof(TracedMaterial))
                .placementMaterialsHash = Hash.xxHash64(bytes)
                .placementMaterialsKnown = true
            }

            .refreshPlacementBlocks()
            let signature = [.revision, .placedCount(), .placementRowsHash, .placementMaterialsHash]
            .placementHash = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref signature), #sizeof(signature)))
            .placementHashGeometry = .revision
            .placementHashKnown = true
        }

        return .placementHash
    }

    private mtd const hashPlacementBlock(block: u64)->u64
    {
        let start = block * PlacementBlockRows
        let count = Math.min(.placedCount() - start, PlacementBlockRows)
        var rows: [PlacementBlockRows] TracedInstance
        for row in count
        {
            rows[row] = deref .placedInstance(start + row)
        }

        let bytes = Swag.makeSlice(cast([*] const u8, ref rows), count * #sizeof(TracedInstance))
        return Hash.xxHash64(bytes, block)
    }

    private mtd refreshPlacementBlocks()
        where ends .placementBlockHashes
    {
        if .placementBlockHashes.isEmpty()
        {
            let count = (.placedCount() + PlacementBlockRows - 1) / PlacementBlockRows
            .placementBlockHashes.resize(count)
            .placementRowsHash = 0
            for block in count
            {
                let digest = .hashPlacementBlock(block)
                .placementBlockHashes[block] = digest
                .placementRowsHash ^= digest
            }
        }
        else
        {
            for block in .placementDirtyBlocks
            {
                let digest = .hashPlacementBlock(block)
                .placementRowsHash ^= .placementBlockHashes[block] ^ digest
                .placementBlockHashes[block] = digest
            }
        }

        .placementDirtyBlocks.clear()
    }

    private mtd dropPlacementBlocks()
    {
        .placementBlockHashes.clear()
        .placementDirtyBlocks.clear()
        .placementHashKnown = false
    }

    private mtd markPlacementBlock(row: u64)
        where ends .placementDirtyBlocks
    {
        if .placementBlockHashes.isEmpty()
        {
            return
        }

        let block = cast(u32, row / PlacementBlockRows)
        if not .placementDirtyBlocks.isEmpty() and .placementDirtyBlocks.back() == block
        {
            return
        }

        if .placementDirtyBlocks.count < .placementBlockHashes.count
        {
            .placementDirtyBlocks.add(block)
        }
        else
        {
            .dropPlacementBlocks()
        }
    }

    private const MinRefitPlacements = 64_u64
    private const SparseRefitLimit = 64_u64
    private const RefitCostLimit = 1.4_f64

    private func hierarchyNodeCost(node: *const Gpu.BvhNode)->f64
    {
        return cast(f64, Gpu.boxArea({min: node.lo, max: node.hi})) * Math.max(node.count, 1)
    }

    private mtd refitPlacementNode(index: u64)->f64
    {
        let node = ref .tlasNodes[index]
        var bounds: Bounds
        if node.count
        {
            for item in node.first until node.first + node.count
            {
                bounds.add(.instanceBoxes[.instanceOrder[item]])
            }
        }
        else
        {
            let left  = ref .tlasNodes[node.first]
            let right = ref .tlasNodes[node.first + 1]
            bounds.add(Bounds{min: left.lo, max: left.hi})
            bounds.add(Bounds{min: right.lo, max: right.hi})
        }

        let lo = bounds.isEmpty() ? Vector3{1, 1, 1} : bounds.min
        let hi = bounds.isEmpty() ? Vector3{-1, -1, -1} : bounds.max
        if not Memory.bytesEqual(ref node.lo, ref lo) or not Memory.bytesEqual(ref node.hi, ref hi)
        {
            node.lo = lo
            node.hi = hi
            .hierarchyDirty.mark(index)
        }

        return cast(f64, Gpu.boxArea(bounds)) * Math.max(node.count, 1)
    }

    // Children follow parents in the BVH. A larger move batch traverses the nodes once in reverse
    // storage order so each parent's children are current.
    private mtd refitPlacementHierarchy()->f64
    {
        var cost = 0.0_f64
        for index in reversed(.tlasNodes.count)
        {
            cost += .refitPlacementNode(index)
        }

        return cost
    }

    // A small batch follows the changed records' leaf ranges from the root, then refits each
    // distinct leaf and ancestor bottom-up. The other nodes keep their bounds and cost.
    private mtd refitPlacementPaths(moved: [..] const u32)->f64
    {
        var paths: Array!{u32}
        paths.reserve(moved.count * 16)
        for placement in moved
        {
            let location = .orderedLocations[placement]
            var index = 0_u32
            for
            {
                paths.add(index)
                let node = ref .tlasNodes[index]
                if node.count
                {
                    break
                }

                let right = node.first + 1
                index = location < .hierarchyStarts[right] ? node.first : right
            }
        }

        if moved.count > 1
        {
            Slice.sort(paths.toSlice())
        }

        var cost = .placementCost
        var last = Swag.U32.Max
        for i in reversed(paths.count)
        {
            let index = paths[i]
            if index != last
            {
                let before = hierarchyNodeCost(ref .tlasNodes[index])
                cost += .refitPlacementNode(index) - before
                last = index
            }
        }

        return cost
    }

    // Returns whether a full build produced a new leaf order.
    private mtd updatePlacementHierarchy(allowRefit: bool, moved: [..] const u32)->bool
    {
        if allowRefit
        {
            let cost = moved.count ? .refitPlacementPaths(moved) : .refitPlacementHierarchy()
            if cost >= 0 and cost <= .placementBuildCost * RefitCostLimit
            {
                .placementCost = cost
                return false
            }
        }

        .tlasNodes.clear()
        discard Gpu.buildBvh(.instanceBoxes.toSlice(), 0, ref .tlasNodes, ref .instanceOrder)
        .reorderInstances()
        .orderedLocations.resize(.instanceOrder.count)
        for instance, location in .instanceOrder
        {
            .orderedLocations[instance] = cast(u32, location)
        }

        .hierarchyDirty.markAll()
        .placementBuildCost = 0
        .hierarchyStarts.clear()
        if .placedCount() >= MinRefitPlacements
        {
            .hierarchyStarts.resize(.tlasNodes.count)
            for index in reversed(.tlasNodes.count)
            {
                let node = ref .tlasNodes[index]
                .hierarchyStarts[index] = node.count ? node.first : .hierarchyStarts[node.first]
                .placementBuildCost += hierarchyNodeCost(node)
            }
        }

        .placementCost = .placementBuildCost
        return true
    }

    private func transformOfPlacement(world: *const RenderWorld, slot: u64)->TracedPlacementTransform
    {
        let transform = world.transforms[slot]
        // The rows of the normal matrix are the inverse's columns for the shader.
        let inverse = world.normalMatrix(slot).m
        let toObject: [3] Vector4 = [{inverse[0, 0], inverse[0, 1], inverse[0, 2], inverse[0, 3]},
                                     {inverse[1, 0], inverse[1, 1], inverse[1, 2], inverse[1, 3]},
                                     {inverse[2, 0], inverse[2, 1], inverse[2, 2], inverse[2, 3]}]
        let skin  = world.jointCounts[slot] != 0 ? SkinDeformation : 0_u8
        let morph = world.weightCounts[slot] != 0 ? MorphDeformation : 0_u8
        return {affineRows(transform), toObject, skin | morph}
    }

    // Reports whether rays can hit `primitive`: a streamed one has no hierarchy until its proxy arrives.
    private mtd const hasGeometry(primitive: u32)->bool => .primitives[primitive].triangleCount != 0

    private mtd const instanceOfPlacement(primitive, slot: u32, transform: Matrix4x4, placement: *const TracedPlacementTransform)->TracedInstance
    {
        var instance = TracedInstance{toWorld: placement.toWorld, toObject: placement.toObject, primitive: primitive}
        if .offsets and .errors[primitive] > 0
        {
            instance.offset = .errors[primitive] * largestScale(transform)
        }

        if .hasClosedGlass and (.materials[.primitives[primitive].material].flags & ClosedGlassFlag) != 0
        {
            instance.coverageSeed = slot + 1
        }

        instance.lightAndPose = cast(u32, (.deformation[primitive] & placement.deformation) != 0)
        return instance
    }

    // Returns the number of ray instances of the world.
    mtd const placedCount()->u64 => .instanceBoxes.count

    // Returns ray instance `index`, counted in the order of the world's slots.
    mtd const placedInstance(index: u64)->*const TracedInstance => ref .ordered[.orderedLocations[index]]

    // Moves the ray instances from the leaf order that `orderedLocations` tells to that of
    // `instanceOrder`, which a full build just wrote.
    private mtd reorderInstances()
    {
        var moved: Array!{TracedInstance}
        moved.reserve(Math.max(.instanceOrder.count, 1))
        for index in .instanceOrder
        {
            moved.add(deref .placedInstance(index))
        }

        // The table of an empty world still binds one record.
        if moved.isEmpty()
        {
            moved.add(TracedInstance{})
        }

        .ordered = #move moved
        .instanceDirty.markAll()
    }

    // Copies the authored binding indices into the order the ray hierarchy uses.
    private mtd repackOrderedIrradiance()
    {
        .orderedIrradiance.clear()
        if not .irradianceIndices.isEmpty()
        {
            .orderedIrradiance.resize((.irradianceIndices.count + 3) & ~3_u64)
            for index, leaf in .instanceOrder
            {
                .orderedIrradiance[leaf] = .irradianceIndices[index]
            }
        }

        .unwrittenIrradiance = true
    }

    // Small edits in a nonblended scene need only the changed world slots when the baked
    // bindings stay fixed. Validate the placement and light ranges before writing.
    private mtd tryPlaceChanges(world: *const RenderWorld, revision: u64)->bool
    {
        if .preparedPlacement == 0 or .preparedWorld != world.lifetime or .preparedInstances != world.instancesRevision or
           .preparedOffsets != .offsets or .placementStarts.count != world.slotCount() + 1 or .tlasNodes.isEmpty() or
           .placedCount() < MinRefitPlacements or .placementBuildCost <= 0 or not Math.isFinite(.placementBuildCost)
        {
            return false
        }

        if .hasBlendedMaterials or .hasVariant or .primitivesChanged or
           .preparedIrradiance != world.irradianceBindingRevision
        {
            return false
        }

        let cursor = world.changeCursor()
        if cursor.origin != .placementCursor.origin or cursor.serial <= .placementCursor.serial or
           cursor.serial - .placementCursor.serial > SparseRefitLimit
        {
            return false
        }

        var slots: Array!{u32}
        if not world.changedSlots(.placementCursor, ref slots)
        {
            return false
        }

        Slice.sort(slots.toSlice())
        var touched = 0_u64
        var unique = 0_u64
        for i in slots.count
        {
            let slot = slots[i]
            if unique and slots[unique - 1] == slot
            {
                continue
            }

            if slot >= world.slotCount()
            {
                return false
            }

            let start = .placementStarts[slot]
            let span = .placementStarts[slot + 1] - start
            let mesh = world.meshes[slot]
            if mesh == NoMesh or world.singular[slot] or not RenderWorld.tracesCell(world.cellFades[slot])
            {
                if span
                {
                    return false
                }

                continue
            }

            var placed = 0_u32
            for primitive in world.meshFirst[mesh] until world.meshFirst[mesh + 1] where .hasGeometry(cast(u32, primitive))
            {
                if placed == span or .placedInstance(start + placed).primitive != primitive
                {
                    return false
                }

                placed += 1
            }

            if placed != span
            {
                return false
            }

            touched += span
            if touched > Math.min(SparseRefitLimit, .placedCount() / 16)
            {
                return false
            }

            if not .lightKeys.isEmpty()
            {
                for index in start until start + span
                {
                    let instance = .placedInstance(index)
                    let light    = instance.lightAndPose >> 1
                    if light and cast(u64, light - 1) + .primitives[instance.primitive].triangleCount > .lightWeights.count
                    {
                        return false
                    }
                }
            }

            slots[unique] = slot
            unique += 1
        }

        var moved: [SparseRefitLimit] u32
        var movedCount = 0_u64
        var changed = false
        var movedLights = false
        for slot in slots.toSlice()[0 until unique]
        {
            let transform = world.transforms[slot]
            let placement = transformOfPlacement(world, slot)
            for index in .placementStarts[slot] until .placementStarts[slot + 1]
            {
                let previous  = .placedInstance(index)
                let primitive = previous.primitive
                let light     = previous.lightAndPose >> 1
                var instance  = .instanceOfPlacement(primitive, slot, transform, ref placement)
                instance.lightAndPose |= light << 1
                if not Memory.bytesEqual(previous, ref instance)
                {
                    .markPlacementBlock(index)
                    let location = .orderedLocations[index]
                    .ordered[location] = instance
                    .instanceDirty.mark(location)
                    changed = true

                    if light
                    {
                        .writeLightTriangles(primitive, transform, instance.deforming(), light - 1)
                        movedLights = true
                    }
                }

                let box = world.primitiveBoxes[primitive].transformed(transform).toBounds()
                if not Memory.bytesEqual(ref .instanceBoxes[index], ref box)
                {
                    .instanceBoxes[index] = box
                    moved[movedCount] = index
                    movedCount += 1
                }
            }
        }

        if movedCount
        {
            if .updatePlacementHierarchy(true, moved[0 until movedCount]) and not .irradianceIndices.isEmpty()
            {
                .repackOrderedIrradiance()
            }
        }

        if changed or movedCount
        {
            .instanceRevision += 1
            .placementHashKnown = false
        }

        if movedLights
        {
            discard .refreshAnimatedLightWeights()
            .finishLightChanges(false)
        }
        else
        {
            if movedCount
            {
                .updateEmitterSparsity()
            }

            .relight()
        }

        .preparedPlacement = revision
        .placementCursor = cursor
        return true
    }

    // Builds the view-independent ray instances and emissive lights of `world` when their inputs
    // changed since the last build, on the CPU alone; [[RayScene.writePlacements]] copies them to
    // the GPU. A frame builds them while the passes of the frame before record, which read none of
    // them.
    mtd place(world: *const RenderWorld)
    {
        // Geometry changed on the CPU. Keep the matching published placements until its
        // replacement tables can be swapped with them.
        if .pendingUpload
        {
            return
        }

        let revision = world.placementRevision
        let selection = ref world.raySelection
        let sameSelection = selection.revision == .preparedSelection
        if sameSelection and revision != 0 and revision == .preparedPlacement and .offsets == .preparedOffsets and
           .preparedIrradiance == world.irradianceBindingRevision
        {
            .relight()
            return
        }

        if sameSelection and not selection.active and .tryPlaceChanges(world, revision)
        {
            return
        }

        var placing: Time.Stopwatch
        placing.start()
        defer { .placementNs = cast(f64, placing.elapsedMicroseconds()) * 1000 }

        // A sparse edit to the current world can keep the topology. A new world, a change to
        // its live set or too many changed bounds take the full build path.
        var allowRefit = .preparedPlacement != 0 and not .tlasNodes.isEmpty() and .offsets == .preparedOffsets and
                         .preparedWorld == world.lifetime and .preparedInstances == world.instancesRevision and
                         .placedCount() >= MinRefitPlacements and .placementBuildCost > 0 and Math.isFinite(.placementBuildCost)
        let refitBudget = .placedCount() / 16
        var movedBoxes = 0_u64
        var movedBounds: [SparseRefitLimit] u32

        // Publish only once all tables are built.
        .preparedPlacement = 0

        // The records may stay identical after a placement revision, for example after moving a light.
        // Compare both inputs exactly: a rotation can preserve the box but change the hit.
        var rebuild = .tlasNodes.isEmpty()
        var changed = false
        var irradianceChanged = false
        var rewriteInstances = false
        var patchedInstances = 0_u64
        let patchLimit = Math.max(16, .placedCount() / 8)
        var count = 0_u64
        if not .placedCount()
        {
            .ordered.clear()
        }

        .lights.clear()
        .lightWeights.clear()
        .lightShares.clear()
        .relit = false
        var emitters   = 0_u64
        var reassigned = false
        var coverageSeeds: Array!{u32}
        if not sameSelection or not selection.active or not revision or revision != .seedRevision or .preparedWorld != world.lifetime
        {
            .selectedSeeds.clear()
        }
        let hasIrradiance = not world.irradianceSlots.isEmpty()
        let trackSlots = not selection.active and world.liveCount >= MinRefitPlacements and not .hasBlendedMaterials and not .hasVariant
        .placementStarts.resize(trackSlots ? world.slotCount() + 1 : 0)
        if not hasIrradiance and not .irradianceIndices.isEmpty()
        {
            .irradianceIndices.clear()
            irradianceChanged = true
        }

        let candidates = selection.active ? selection.slots.count : world.slotCount()
        for index in candidates
        {
            let slot = selection.active ? cast(u64, selection.slots[index]) : index
            if trackSlots
            {
                .placementStarts[slot] = cast(u32, count)
            }

            let mesh = world.meshes[slot]
            if mesh == NoMesh or
               world.singular[slot] or
               not RenderWorld.tracesCell(world.cellFades[slot])
            {
                continue
            }

            // A primitive whose geometry has not arrived traces nothing. Its publication places it.
            var first = world.meshFirst[mesh]
            let end   = world.meshFirst[mesh + 1]
            while first < end and not .hasGeometry(first)
            {
                first += 1
            }

            if first == end
            {
                continue
            }

            let transform = world.transforms[slot]
            let placement = transformOfPlacement(world, slot)
            let irradiance = hasIrradiance ? world.bakedIrradianceOf(cast(u32, slot)) : 0
            for primitive in first until end where .hasGeometry(cast(u32, primitive))
            {
                var instance = .instanceOfPlacement(cast(u32, primitive), cast(u32, slot), transform, ref placement)
                if .hasBlendedMaterials and .materials[.primitives[primitive].material].flags & BlendedFlag
                {
                    if selection.active
                    {
                        // Proxy publication changes the ray tables independently of
                        // the authored placements. Reuse their stable identities.
                        if .selectedSeeds.isEmpty()
                        {
                            .selectedSeeds = placementCoverageSeeds(world)
                            .seedRevision = revision
                        }

                        instance.coverageSeed = .selectedSeeds[index]
                    }
                    else
                    {
                        if coverageSeeds.isEmpty()
                        {
                            coverageSeeds = placementCoverageSeeds(world)
                        }

                        instance.coverageSeed = coverageSeeds[slot]
                    }
                }

                if not .emission[primitive].isEmpty()
                {
                    // A transform change moves a proposal but preserves its barycentrics.
                    let key: [4] u32 = [cast(u32, slot), world.generations[slot], cast(u32, primitive), .primitives[primitive].triangleCount]
                    if emitters == .lightKeys.count
                    {
                        .lightKeys.add(key)
                        reassigned = true
                    }
                    else if Memory.compare(ref key, ref .lightKeys[emitters], #sizeof(key)) != 0
                    {
                        .lightKeys[emitters] = key
                        reassigned = true
                    }

                    emitters += 1
                    instance.lightAndPose |= (cast(u32, .lights.count) + 1) << 1
                    .addLights(cast(u32, primitive), transform, instance.deforming())
                }

                if hasIrradiance
                {
                    if count == .irradianceIndices.count
                    {
                        .irradianceIndices.add(irradiance)
                        irradianceChanged = true
                    }
                    else if .irradianceIndices[count] != irradiance
                    {
                        .irradianceIndices[count] = irradiance
                        irradianceChanged = true
                    }
                }

                let box = world.primitiveBoxes[primitive].transformed(transform).toBounds()
                if count == .placedCount()
                {
                    .orderedLocations.add(cast(u32, .ordered.count))
                    .ordered.add(instance)
                    .instanceBoxes.add(box)
                    rebuild = true
                    allowRefit = false
                }
                else
                {
                    if (rebuild and not allowRefit) or not Memory.bytesEqual(ref .instanceBoxes[count], ref box)
                    {
                        .instanceBoxes[count] = box
                        rebuild = true
                        if allowRefit
                        {
                            if movedBoxes < movedBounds.count
                            {
                                movedBounds[movedBoxes] = cast(u32, count)
                            }

                            movedBoxes += 1
                            allowRefit = movedBoxes <= refitBudget
                        }
                    }

                    // Update rows where the shaders already find them. A full rebuild moves them
                    // to the new leaf order later. It and a dense edit upload the entire table.
                    let fullBuild = rebuild and not allowRefit
                    let location  = .orderedLocations[count]
                    if fullBuild or not Memory.bytesEqual(ref .ordered[location], ref instance)
                    {
                        .ordered[location] = instance
                        changed = true
                        rewriteInstances = rewriteInstances or fullBuild or patchedInstances >= patchLimit
                        if not rewriteInstances
                        {
                            .instanceDirty.mark(location)
                            patchedInstances += 1
                        }
                    }
                }

                count += 1
            }
        }

        if trackSlots
        {
            .placementStarts[world.slotCount()] = cast(u32, count)
        }

        rebuild = rebuild or count != .placedCount()
        var reordered = false
        if rebuild
        {
            .instanceBoxes.resize(count)
            let sparse: [..] const u32 = movedBoxes <= movedBounds.count ? movedBounds[0 until movedBoxes] : []
            reordered = .updatePlacementHierarchy(allowRefit and count == .instanceOrder.count, sparse)
        }

        if rewriteInstances
        {
            .instanceDirty.markAll()
        }

        if reordered or irradianceChanged
        {
            if hasIrradiance
            {
                .irradianceIndices.resize(count)
            }

            .repackOrderedIrradiance()
        }

        if changed or rebuild or irradianceChanged
        {
            .instanceRevision += 1
            if changed or rebuild
            {
                .dropPlacementBlocks()
            }
        }

        reassigned = reassigned or emitters != .lightKeys.count
        .lightKeys.resize(emitters)
        .finishLightChanges(reassigned)

        .preparedWorld     = world.lifetime
        .preparedSelection = selection.revision
        .preparedInstances = world.instancesRevision
        .preparedPlacement = revision
        .preparedOffsets   = .offsets
        .preparedIrradiance = world.irradianceBindingRevision
        .placementCursor   = world.changeCursor()
    }

    // Refreshes the probabilities and the reference areas for temporal light samples.
    // Rigid transforms can round an area slightly. A fixed reference prevents a gradual
    // area change from escaping invalidation in many small steps.
    private mtd finishLightChanges(reassigned: bool)
    {
        .lightAreas.resize(.lights.count)
        .updateLightDistribution()
        var invalidate = reassigned
        for ref light, index in .lights
        {
            let area = .lightAreas[index]
            if invalidate or Math.abs(light.area - area) > area * 0.00001
            {
                .lightAreas[index] = light.area
                invalidate         = true
            }
        }

        .updateEmitterSparsity()
        if invalidate
        {
            .lightRevision += 1
        }

        if .lights.isEmpty()
        {
            .lights.add(EmissiveTriangle{})
            .lightTable.entries.add(AliasEntry{})
        }

        .unwrittenLights = true
    }
}
