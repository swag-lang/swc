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
// slot that becomes live outside the tree, a change of the number of slots, or boxes grown past
// twice the area they had once built, builds the tree again, with a new generation: the
// visibility the pass keeps per node is read only under the generation that wrote it.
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
    builtArea:  f64     // Area of the boxes of the leaves when the tree was built,
    area:       f64     // and now.
}

// One slot to place in the tree: the center of its box and its slot.
private struct InstanceTreeItem
{
    center: Vector3
    slot:   u32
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
    {
        var rebuild = dirty.whole or .leafOf.count != records.count or not .nodeCount
        if not rebuild
        {
            for slot in dirty.indices where .leafOf[slot] == NoNode and holds(records[slot])
            {
                rebuild = true
                break
            }
        }

        if not rebuild
        {
            .refit(records, dirty.indices.toSlice())
            rebuild = .area > .builtArea * 2 + 1e-6
        }

        if rebuild
        {
            .build(records)
        }
    }

    // Writes what changed to the GPU.
    mtd write(device: IDevice) fail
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

    // Builds the tree of `records` anew.
    private mtd build(records: [..] const CullRecord)
    {
        var items: Array!{InstanceTreeItem}
        .leafOf.clear()
        .leafOf.resize(records.count)
        for record, slot in records
        {
            .leafOf[slot] = NoNode
            if holds(record)
            {
                items.add({record.center, cast(u32, slot)})
            }
        }

        order(items.toSlice())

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
        .area = 0
        for node in nodes
        {
            let box = .boxOf(records, node)
            .setBox(node, box)
            if node < leaves
            {
                .area += areaOf(box)
            }
        }

        .builtArea = .area
        .dirty.markAll()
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
        for slot in changed where .leafOf[slot] != NoNode
        {
            nodes.add(.leafOf[slot])
        }

        sortUnique(ref nodes)

        // Each pass takes the boxes of one level and gathers the parents of those that changed.
        while not nodes.isEmpty()
        {
            var above: Array!{u32}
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

                .setBox(node, box)
                let parent = .parents[node]
                if parent != NoNode
                {
                    above.add(parent)
                }
            }

            sortUnique(ref above)
            nodes = above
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

    // Orders `items` so that each run of `Fanout` slots, and each run of `Fanout` runs of the level
    // below at every level, holds a compact region: splits them along the longest axis of their
    // centers, the first half holding whole subtrees of the largest level the items span.
    private func order(items: [..] InstanceTreeItem)
    {
        let leaves = (items.count + Fanout - 1) / Fanout
        if leaves <= 1
        {
            return
        }

        var low  = items[0].center
        var high = low
        for item in items
        {
            low  = Vector3.min(low, item.center)
            high = Vector3.max(high, item.center)
        }

        let size = high - low
        let axis = size.x >= size.y and size.x >= size.z ? 0_u32 : size.y >= size.z ? 1 : 2
        Slice.sort(items, func|axis|(a, b: InstanceTreeItem)->s32
        {
            let left  = axis == 0 ? a.center.x : axis == 1 ? a.center.y : a.center.z
            let right = axis == 0 ? b.center.x : axis == 1 ? b.center.y : b.center.z
            if left != right
            {
                return left < right ? -1 : 1
            }

            return a.slot < b.slot ? -1 : a.slot > b.slot ? 1 : 0
        })

        // The first half takes whole subtrees of the largest level below the one the items fill.
        var unit = 1_u64
        while unit * Fanout < leaves
        {
            unit *= Fanout
        }

        let groups = (leaves + unit - 1) / unit
        let split  = Math.min((groups + 1) / 2 * unit * Fanout, items.count)
        order(items[0 until split])
        order(items[split until items.count])
    }
}
