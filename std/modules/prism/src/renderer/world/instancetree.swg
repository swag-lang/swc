#global internal

using Core, Core.Math

// A hierarchy of boxes over the instance slots of a draw table, which the instance culling pass
// tests from the top down before the slots (std.prism.135, [[GpuCulling]]).
//
// Its leaves hold up to `Fanout` slots each and every node above up to `Fanout` nodes, so that one
// workgroup of the pass tests the children of one node. The build orders the live undeformed
// slots by space, whatever their order in the table: it splits them along the longest axis of
// their centers, each half holding whole subtrees of the levels above, so that each node holds a
// compact region. A node's box holds the boxes of every live undeformed slot below it, widened for
// the rounding of its center and half extents: a node out of view, or hidden, holds no slot the
// pass keeps, and leaving its subtree out keeps whatever its slots' own tests would keep.
//
// When slots move, the boxes of their leaves and of the nodes above are taken again (refit). A
// slot that becomes live outside the tree, a slot of the tree dropped from the end of the table, or
// a doubling in the area of leaves or the estimated traversal through interior nodes builds the
// tree again. A new generation keeps visibility from being read for nodes that have moved to
// other positions in the tree. Slots outside the tree come and go at the end of the table.
//
// The pass reads the header, then two elements per node, the center with the first child, the
// half extents with the number of children, then the slots of each leaf. A leaf's first child is
// the word of its first slot; a node's, the index of its first child node. Nodes are numbered
// level by level from the leaves; the last one is the root.
struct InstanceTree
{
    buffer:   ElementArray
    elements: Array!{Vector4}     // The header, the nodes and the slots of the leaves, as last written.
    dirty:    DirtyRecords        // Records of two elements of `elements` to write to `buffer`.

    leafOf:  Array!{u32}     // Leaf of each slot, `NoNode` for a slot outside the tree.
    parents: Array!{u32}     // Parent of each node, `NoNode` for the root.

    levels:     u32     // Levels of nodes, from the leaves to the root.
    leaves:     u32     // Nodes of the first level, numbered first.
    nodeCount:  u32
    generation: u32
    builtArea:        f64    // Total leaf area at the last build.
    area:             f64
    builtBranchCost:  f64    // Interior area weighted by the number of child tests, excluding the root.
    branchCost:       f64
}

// One slot to place in the tree: the center of its box and its slot.
private struct InstanceTreeItem
{
    center: Vector3
    slot:   u32
    key:    u64     // Order along the axis being split, with the slot to tell equal centers apart.
}

private struct InstanceTreeRange
{
    first, end: u64
}

impl InstanceTree
{
    // Children of a node, slots of a leaf: the invocations of one workgroup of the pass.
    const Fanout = 64_u64

    // Levels of nodes the header has room for: `Fanout` to the eighth power of slots.
    const MaxLevels = 8_u32

    // Elements of the header: the levels, the nodes, the generation and the element where the
    // slots of the leaves start, then the first node of each level.
    const HeaderElements = 4_u64

    const NoNode = Swag.U32.Max

    // Words of the culled buffer a pass of the tree needs over `rows` views: the counts of the
    // slots and nodes tested, the indirect arguments of the dispatch of each level, then two
    // words per node a level keeps, its node and its view.
    mtd const scratchWords(rows: u64)->u64 => 2 + cast(u64, MaxLevels) * 4 + cast(u64, .nodeCount) * rows * 2

    // Reports whether the pass may keep slot `record`: live, undeformed, with a box.
    func holds(record: CullRecord)->bool => record.mesh != NoMesh and not (record.flags & CullRecord.Deformed) and record.extent.x >= 0

    // Takes the tree of the culling records `records`, of which `dirty` marks those that changed
    // since the last call: builds it again when needed, refits the boxes of the changed slots
    // otherwise.
    mtd update(records: [..] const CullRecord, dirty: *const DirtyRecords)
        where ends .dirty.indices
        where ends .elements
        where ends .leafOf
        where ends .parents
    {
        if not .tryRefit(records, dirty)
        {
            .build(records)
        }
    }

    // Refits this tree when it covers every live slot and its bounds stay compact.
    // The caller replaces the tree or uses flat culling if this returns false.
    mtd tryRefit(records: [..] const CullRecord, dirty: *const DirtyRecords)->bool
        where ends .dirty.indices
        where ends .leafOf
    {
        if dirty.whole or not .nodeCount or not .resizeSlots(records)
        {
            return false
        }

        for slot in dirty.indices where .leafOf[slot] == NoNode and holds(records[slot])
        {
            return false
        }

        .refit(records, dirty.indices.toSlice())
        return not (.area > .builtArea * 2 + 1e-6 or .branchCost > .builtBranchCost * 2 + 1e-6)
    }

    // Writes what changed to the GPU.
    mtd write(device: IDevice) fail
        where ends .dirty.runs
    {
        try .dirty.write(device, ref .buffer, .elements.toSlice(), 2)
    }

    // Destroys the tree on `device`; the next update builds it again.
    mtd release(device: IDevice)
    {
        .buffer.release(device)
        .elements.clear()
        .leafOf.clear()
        .parents.clear()
        .nodeCount = 0
        .leaves    = 0
        .levels    = 0
        .dirty.markAll()
    }

    // Follows a change of the number of slots, and returns whether the tree still stands: no new
    // slot belongs to it, and it held none of the slots dropped.
    private mtd resizeSlots(records: [..] const CullRecord)->bool
    {
        let count = .leafOf.count
        for slot in records.count until count where .leafOf[slot] != NoNode
        {
            return false
        }

        for slot in count until records.count where holds(records[slot])
        {
            return false
        }

        .leafOf.resize(records.count)
        for slot in count until records.count
        {
            .leafOf[slot] = NoNode
        }

        return true
    }

    // Builds the tree of `records` anew.
    mtd build(records: [..] const CullRecord, parallelOrder = true)
    {
        var items: Array!{InstanceTreeItem}
        .leafOf.clear()
        .leafOf.resize(records.count)
        for record, slot in records
        {
            .leafOf[slot] = NoNode
            if holds(record)
            {
                items.add({center: record.center, slot: cast(u32, slot)})
            }
        }

        if parallelOrder
        {
            orderTree(items.toSlice())
        }
        else
        {
            order(items.toSlice())
        }

        // The nodes of each level, from the leaves up to a single root.
        var sizes: [MaxLevels] u64
        sizes[0] = Math.max((items.count + Fanout - 1) / Fanout, 1)
        .levels  = 1
        while sizes[.levels - 1] > 1 and .levels < MaxLevels
        {
            sizes[.levels] = (sizes[.levels - 1] + Fanout - 1) / Fanout
            .levels        += 1
        }

        var firsts: [MaxLevels] u64
        var nodes = 0_u64
        for level in .levels
        {
            firsts[level] = nodes
            nodes         += sizes[level]
        }

        // The header, the nodes, then the slots of the leaves, `Fanout` to a leaf.
        let leaves    = sizes[0]
        let slotsFrom = HeaderElements + nodes * 2
        .leaves     = cast(u32, leaves)
        .nodeCount  = cast(u32, nodes)
        .generation += 1
        .elements.clear()
        .elements.resize(slotsFrom + leaves * Fanout / 4)
        .parents.clear()
        .parents.resize(nodes)
        let header = .words()
        header[0] = .levels
        header[1] = .nodeCount
        header[2] = .generation
        header[3] = cast(u32, slotsFrom)
        for level in .levels
        {
            header[4 + level] = cast(u32, firsts[level])
        }

        let slots = .words() + slotsFrom * 4
        for leaf in leaves
        {
            let first = leaf * Fanout
            let count = Math.min(Fanout, items.count - Math.min(first, items.count))
            for child in count
            {
                let slot = items[first + child].slot
                slots[first + child] = slot
                .leafOf[slot]        = cast(u32, leaf)
            }

            .setLinks(leaf, slotsFrom * 4 + first, count)
        }

        for level in 1 until .levels
        {
            let below = sizes[level - 1]
            for index in sizes[level]
            {
                let node  = firsts[level] + index
                let first = index * Fanout
                let count = Math.min(Fanout, below - first)
                .setLinks(node, firsts[level - 1] + first, count)
                for child in count
                {
                    .parents[firsts[level - 1] + first + child] = cast(u32, node)
                }
            }
        }

        .parents[nodes - 1] = NoNode

        // The boxes, from the leaves up.
        .dirty.markAll()
        .area       = 0
        .branchCost = 0
        for node in nodes
        {
            let box = .boxOf(records, node)
            .setBox(node, box)
            if node < leaves
            {
                .area += areaOf(box)
            }
            else if node + 1 < nodes
            {
                .branchCost += branchCostOf(box)
            }
        }

        .builtArea       = .area
        .builtBranchCost = .branchCost
    }

    // Takes again the boxes of the leaves of the slots `changed` and of the nodes above them.
    private mtd refit(records: [..] const CullRecord, changed: [..] const u32)
    {
        func sortUnique(values: *Array!{u32})
        {
            if values.count < 2
            {
                return
            }

            Slice.sort(values.toSlice())
            var write = 0_u64
            for read in values.count
            {
                let value = values[read]
                if write and values[write - 1] == value
                {
                    continue
                }

                values[write] = value
                write         += 1
            }

            values.resize(write)
        }

        var nodes: Array!{u32}
        nodes.reserve(Math.min(changed.count, cast(u64, .leaves)))
        // A dense edit can name the same leaf many times. Deduplicate before
        // sorting so temporary storage and sort work follow the number of leaves.
        if changed.count > .leaves
        {
            var seen: BitArray
            seen.resize(.leaves)
            for slot in changed
            {
                let leaf = .leafOf[slot]
                if leaf != NoNode and not seen[leaf]
                {
                    seen[leaf] = true
                    nodes.add(leaf)
                }
            }
        }
        else
        {
            for slot in changed where .leafOf[slot] != NoNode
            {
                nodes.add(.leafOf[slot])
            }
        }

        sortUnique(ref nodes)

        // Each pass takes the boxes of one level and gathers the parents of those that changed.
        // Reuse both arrays across levels instead of allocating a new parent list at each level.
        var above: Array!{u32}
        while not nodes.isEmpty()
        {
            above.clear()
            above.reserve(Math.min(nodes.count, cast(u64, .nodeCount - .leaves)))
            for node in nodes
            {
                let box = .boxOf(records, node)
                if Memory.bytesEqual(ref .elements[HeaderElements + cast(u64, node) * 2], ref box[0]) and
                   Memory.bytesEqual(ref .elements[HeaderElements + cast(u64, node) * 2 + 1], ref box[1])
                {
                    continue
                }

                if not .isNode(node)
                {
                    .area += areaOf(box) - areaOf(.boxAt(node))
                }
                else if node + 1 < .nodeCount
                {
                    .branchCost += branchCostOf(box) - branchCostOf(.boxAt(node))
                }

                .setBox(node, box)
                let parent = .parents[node]
                if parent != NoNode
                {
                    above.add(parent)
                }
            }

            sortUnique(ref above)
            swap(ref nodes, ref above)
        }
    }

    // Reports whether `node` lies above the leaves.
    private mtd const isNode(node: u32)->bool => node >= .leaves

    // Returns the words of `elements`.
    private mtd const words()->[*] u32 => cast([*] u32, cast(*void, .elements.storage()))

    // Writes the first child and the number of children of `node`.
    private mtd setLinks(node, first, count: u64)
    {
        let at = HeaderElements + node * 2
        .elements[at].w     = cast #bit (f32, cast(u32, first))
        .elements[at + 1].w = cast #bit (f32, cast(u32, count))
    }

    // Writes the box of `node`, keeping its links, and marks it to be written.
    private mtd setBox(node: u64, box: [2] Vector4)
    {
        let at = HeaderElements + node * 2
        .elements[at]     = {box[0].x, box[0].y, box[0].z, .elements[at].w}
        .elements[at + 1] = {box[1].x, box[1].y, box[1].z, .elements[at + 1].w}
        .dirty.mark(2 + node)
    }

    // Returns the stored box of `node`, with its links.
    private mtd const boxAt(node: u64)->[2] Vector4
    {
        let at = HeaderElements + node * 2
        return [.elements[at], .elements[at + 1]]
    }

    // Returns the box of `node` from its children, with its links: that of the live undeformed
    // slots of a leaf, or of the children of a node, widened for the rounding of its center and
    // half extents; an empty box without any.
    private mtd const boxOf(records: [..] const CullRecord, node: u64)->[2] Vector4
    {
        let at    = HeaderElements + node * 2
        let first = cast(u64, cast #bit (u32, .elements[at].w))
        let count = cast(u64, cast #bit (u32, .elements[at + 1].w))
        var low   = Vector3{Swag.F32.Max, Swag.F32.Max, Swag.F32.Max}
        var high  = Vector3{-Swag.F32.Max, -Swag.F32.Max, -Swag.F32.Max}
        var found = false
        let words = .words()
        for child in count
        {
            var center, extent: Vector3
            if .isNode(cast(u32, node))
            {
                let box = .boxAt(first + child)
                center = {box[0].x, box[0].y, box[0].z}
                extent = {box[1].x, box[1].y, box[1].z}
            }
            else
            {
                let record = records[words[first + child]]
                if not holds(record)
                {
                    continue
                }

                center = record.center
                extent = record.extent
            }

            if extent.x < 0
            {
                continue
            }

            low   = Vector3.min(low, center - extent)
            high  = Vector3.max(high, center + extent)
            found = true
        }

        var result: [2] Vector4 = [{0, 0, 0, .elements[at].w}, {-1, -1, -1, .elements[at + 1].w}]
        if found
        {
            let center = (low + high) * 0.5
            let extent = (high - low) * 0.5
            let margin = Vector3.max(low.absolute(), high.absolute()) * 1e-6 + extent * 1e-6
            let grown  = extent + margin
            result[0] = {center.x, center.y, center.z, .elements[at].w}
            result[1] = {grown.x, grown.y, grown.z, .elements[at + 1].w}
        }

        return result
    }

    // Returns half the area of the surface of box `box`, zero for an empty one.
    private func areaOf(box: [2] Vector4)->f64
    {
        if box[1].x < 0
        {
            return 0
        }

        let x = cast(f64, box[1].x)
        let y = cast(f64, box[1].y)
        let z = cast(f64, box[1].z)
        return 4 * (x * y + y * z + z * x)
    }

    // A branch that survives culling makes the GPU test each of its children.
    private func branchCostOf(box: [2] Vector4)->f64 => areaOf(box) * cast(f64, cast #bit (u32, box[1].w))

    // Partitions the top of a large tree first. The resulting subtrees can be ordered
    // in parallel without changing which slots belong to each leaf.
    private func orderTree(items: [..] InstanceTreeItem)
    {
        if items.count < 32768
        {
            order(items)
            return
        }

        const Depth = 3
        var limits: [1 << Depth] InstanceTreeRange
        limits[0] = {0, items.count}
        for level in Depth
        {
            for index in reversed(1_u64 << level)
            {
                let part  = limits[index]
                let slice = items[part.first until part.end]
                let split = slice.count > Fanout ? part.first + splitTree(slice) : part.end
                limits[index * 2]     = {part.first, split}
                limits[index * 2 + 1] = {split, part.end}
            }
        }

        parallel for |items, ref limits| index in limits.count
        {
            let part = limits[index]
            order(items[part.first until part.end])
        }
    }

    // Orders `items` so that each run of `Fanout` slots, and each run of `Fanout` runs of the level
    // below at every level, holds a compact region: splits them along the longest axis of their
    // centers, the first half holding whole subtrees of the largest level the items span. A split
    // needs the members of each half alone, not their order. The slots of a leaf follow the table.
    private func order(items: [..] InstanceTreeItem)
    {
        if items.count <= Fanout
        {
            Slice.sort(items, func(a, b: InstanceTreeItem)->s32 => a.slot <=> b.slot)
            return
        }

        let split = splitTree(items)
        order(items[0 until split])
        order(items[split until items.count])
    }

    private func splitTree(items: [..] InstanceTreeItem)->u64
    {
        var low  = items[0].center
        var high = low
        for item in items
        {
            low  = Vector3.min(low, item.center)
            high = Vector3.max(high, item.center)
        }

        let size = high - low
        let axis = size.x >= size.y and size.x >= size.z ? 0_u32 : size.y >= size.z ? 1 : 2
        for ref item in items
        {
            let center = axis == 0 ? item.center.x : axis == 1 ? item.center.y : item.center.z
            item.key = splitKey(center, item.slot)
        }

        // The first half takes whole subtrees of the largest level below the one the items fill.
        let leaves = (items.count + Fanout - 1) / Fanout
        var unit = 1_u64
        while unit * Fanout < leaves
        {
            unit *= Fanout
        }

        let groups = (leaves + unit - 1) / unit
        let split  = Math.min((groups + 1) / 2 * unit * Fanout, items.count)
        splitAt(items, split)
        return split
    }

    // Returns a key that orders slots by `center`, then by `slot`. It is distinct for each slot and
    // totally ordered whatever the bits of `center`.
    #[Swag.Inline]
    private func splitKey(center: f32, slot: u32)->u64
    {
        const Sign = 0x8000_0000_u32
        let bits    = cast #bit (u32, center)
        let ordered = bits == Sign ? Sign : bits & Sign ? ~bits : bits | Sign
        return (cast(u64, ordered) << 32) | slot
    }

    // Moves the `split` items of the lowest keys to the front of `items`, in no order.
    private func splitAt(items: [..] InstanceTreeItem, split: u64)
    {
        if split >= items.count
        {
            return
        }

        // Each step partitions the range that holds the boundary around a sampled key. Poor samples
        // in a row fall back to a sort, which bounds the work.
        var low   = 0_u64
        var high  = items.count - 1
        var steps = 0_u64
        for var size = items.count; size; size >>= 1
        {
            steps += 2
        }

        while low < high
        {
            if not steps
            {
                Slice.sort(items[low to high], func(a, b: InstanceTreeItem)->s32 => a.key <=> b.key)
                return
            }

            steps -= 1
            let first  = items[low].key
            let middle = items[low + (high - low) / 2].key
            let last   = items[high].key
            let pivot  = Math.max(Math.min(first, middle), Math.min(Math.max(first, middle), last))

            // The pivot, then the items already exchanged, stop both scans inside the range.
            var left  = cast(s64, low)
            var right = cast(s64, high)
            while left <= right
            {
                while items[left].key < pivot
                {
                    left += 1
                }

                while items[right].key > pivot
                {
                    right -= 1
                }

                if left <= right
                {
                    swap(ref items[left], ref items[right])
                    left  += 1
                    right -= 1
                }
            }

            // Items between the two scans equal the pivot, which is then in its place.
            if cast(s64, split) <= right
            {
                high = cast(u64, right)
            }
            else if cast(s64, split) >= left
            {
                low = cast(u64, left)
            }
            else
            {
                return
            }
        }
    }
}
