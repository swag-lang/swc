#global internal

using Core, Core.Math

// Group adjacent placements without changing the order for picking, transparent
// draws or baked lighting. Record a common mesh only when the whole block can
// be rejected by the same eligibility test.
struct StillBlock
{
    box: WorldBox
    first, end: u32
    mesh: u32
    mirrored: u32
}

impl RenderWorld
{
    mtd indexStillBlocks()
    {
        if not .still or .slotCount() < InstanceTree.Fanout
        {
            return
        }

        .stillBlocks.reserve((.slotCount() + InstanceTree.Fanout - 1) / InstanceTree.Fanout)
        var first = 0_u64
        while first < .slotCount()
        {
            var mesh = .meshes[first]
            var bounds: Bounds
            var mirrored = 0_u32
            var end = first
            var limit = Math.min(first + InstanceTree.Fanout, .slotCount())
            // Start the next leaf at a mesh boundary when a run crosses
            // the cut. Keep short unrelated runs together so a catalog of
            // unique meshes still has one leaf per group of slots.
            if limit < .slotCount() and .meshes[limit - 1] == .meshes[limit]
            {
                var start = limit - 1
                while start > first and .meshes[start - 1] == .meshes[limit]
                {
                    start -= 1
                }

                if start > first
                {
                    limit = start
                }
            }

            while end < limit
            {
                let box = .boxes[end]
                if not box.isEmpty()
                {
                    bounds.add(box.center - box.extent)
                    bounds.add(box.center + box.extent)
                }

                if mesh != NoMesh and (.meshes[end] != mesh or .isDeformed(end) or .cellFades[end] != 0)
                {
                    mesh = NoMesh
                }

                mirrored += .mirrored[end] ? 1 : 0
                end += 1
            }

            var box = WorldBox.from(bounds)
            if not box.isEmpty()
            {
                box.extent += Vector3.max(bounds.min.absolute(), bounds.max.absolute()) * 1e-6 + box.extent * 1e-6
            }

            .stillBlocks.add({box, cast(u32, first), cast(u32, end), mesh, mirrored})
            first = end
        }
    }

    // Subtract only whole, homogeneous blocks that the instance shader must
    // reject. Mixed blocks keep their original capacity. Shadow and ray views
    // still use the full table, independently of this camera.
    mtd const cameraCounts(planes: CullPlanes, counts: *Array!{u32})
    {
        for ref block in .stillBlocks where block.mesh != NoMesh and planes.classify(block.box) == .Outside
        {
            let at = cast(u64, block.mesh) * 2
            counts[at] -= block.end - block.first - block.mirrored
            if block.mirrored
            {
                counts[at + 1] -= block.mirrored
            }
        }
    }

    mtd const cullStillBlocks(filter: CullFilter, planes: CullPlanes, items: *Array!{DrawItem})
        where ends items
    {
        for ref block in .stillBlocks
        {
            if block.mesh < filter.meshes.count and filter.meshes[block.mesh]
            {
                continue
            }

            if planes.classify(block.box) == .Outside
            {
                continue
            }

            for slot in block.first until block.end
            {
                if block.mesh == NoMesh and (.isDeformed(slot) or .cellFades[slot] != 0)
                {
                    .cullSlot(planes, slot, items)
                }
                else
                {
                    .cullSlot(planes, slot, items, filter.primitives)
                }
            }
        }
    }
}
