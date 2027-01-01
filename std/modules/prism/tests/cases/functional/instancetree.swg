#global private

using Core, Core.Math

// Returns the culling record of an instance of mesh 0 around `center`.
func boxAt(center: Vector3)->CullRecord => {center: center, mesh: 0, extent: {0.25, 0.5, 0.75}}

// Returns a record the tree leaves out: a deformed instance.
func deformedAt(center: Vector3)->CullRecord
{
    var result = boxAt(center)
    result.flags = CullRecord.Deformed
    return result
}

// Returns the slots of each leaf in the order of the leaves, as a tree built by sorting every range
// whole along the longest axis of its centers holds them.
func sortedLeaves(records: [..] const CullRecord)->Array!{u32}
{
    func split(records: [..] const CullRecord, slots: [..] u32)
    {
        const Fanout = InstanceTree.Fanout
        let leaves = (slots.count + Fanout - 1) / Fanout
        if leaves <= 1
        {
            Slice.sort(slots)
            return
        }

        var low  = records[slots[0]].center
        var high = low
        for slot in slots
        {
            low  = Vector3.min(low, records[slot].center)
            high = Vector3.max(high, records[slot].center)
        }

        let size = high - low
        let axis = size.x >= size.y and size.x >= size.z ? 0 : size.y >= size.z ? 1 : 2
        Slice.sort(slots, func|records, axis|(a, b: u32)->s32
        {
            let p     = records[a].center
            let q     = records[b].center
            let left  = axis == 0 ? p.x : axis == 1 ? p.y : p.z
            let right = axis == 0 ? q.x : axis == 1 ? q.y : q.z
            return left != right ? left <=> right : a <=> b
        })

        var unit = 1_u64
        while unit * Fanout < leaves
        {
            unit *= Fanout
        }

        let groups = (leaves + unit - 1) / unit
        let first  = Math.min((groups + 1) / 2 * unit * Fanout, slots.count)
        split(records, slots[0 until first])
        split(records, slots[first until slots.count])
    }

    var result: #returntype
    for record, slot in records where InstanceTree.holds(record)
    {
        result.add(cast(u32, slot))
    }

    split(records, result.toSlice())
    return result
}

// Requires `tree` to hold each slot of `records` it may keep in one leaf, in the leaves of a tree
// built by whole sorts, and each box to hold those below it.
func requireTree(tree: *const InstanceTree, records: [..] const CullRecord)
{
    let expected  = sortedLeaves(records)
    let words     = cast([*] const u32, cast(*const void, tree.elements.storage()))
    let slotsFrom = cast(u64, words[3]) * 4
    var held      = 0_u64
    Swag.require(words[0] == tree.levels and words[1] == tree.nodeCount and words[2] == tree.generation)
    Swag.require(tree.leafOf.count == records.count)
    for node in tree.nodeCount
    {
        let at       = InstanceTree.HeaderElements + cast(u64, node) * 2
        let center   = tree.elements[at]
        let extent   = tree.elements[at + 1]
        let first    = cast(u64, cast #bit (u32, center.w))
        let children = cast(u64, cast #bit (u32, extent.w))
        for child in children
        {
            var inner, reach: Vector3
            if node < tree.leaves
            {
                let slot = words[first + child]
                Swag.require(first + child == slotsFrom + held and slot == expected[held], "a leaf holds other slots")
                Swag.require(tree.leafOf[slot] == node)
                inner = records[slot].center
                reach = records[slot].extent
                held  += 1
            }
            else
            {
                Swag.require(tree.parents[first + child] == node)
                let below = InstanceTree.HeaderElements + (first + child) * 2
                inner = {tree.elements[below].x, tree.elements[below].y, tree.elements[below].z}
                reach = {tree.elements[below + 1].x, tree.elements[below + 1].y, tree.elements[below + 1].z}
            }

            Swag.require(Math.abs(inner.x - center.x) + reach.x <= extent.x and
                         Math.abs(inner.y - center.y) + reach.y <= extent.y and
                         Math.abs(inner.z - center.z) + reach.z <= extent.z,
                         "a box leaves a child out")
        }
    }

    Swag.require(held == expected.count)
}

// Marks nothing changed, as the draw table does once it wrote its records.
func clean(dirty: *DirtyRecords)
{
    dirty.whole = false
    dirty.indices.clear()
}

// The tree holds the slots of each leaf that whole sorts give, for shuffled grids, coincident
// centers, both zeros, ordered rows, and every count around a full leaf and a full level.
#test
{
    for layout in 5
    {
        for count in [0_u64, 1, 63, 64, 65, 129, 4095, 4097, 6000, 40_001] where count < 40_001 or layout == 0
        {
            var records: Array!{CullRecord}
            var seed = 0x2545_F491_u64 + count
            for index in count
            {
                seed = seed * #wrap 6364136223846793005 + #wrap 1442695040888963407
                let at     = cast(f32, index)
                var center = Vector3{cast(f32, (seed >> 20) % 97) - 48, cast(f32, (seed >> 32) % 31) - 15, cast(f32, (seed >> 44) % 61) - 30}
                switch layout
                {
                case 1:  center = {3, -2, 1}
                case 2:  center = {index % 2 ? 0_f32 : -0_f32, 0, 0}
                case 3:  center = {at, 0, 0}
                case 4:  center = {0, -at, cast(f32, index % 7)}
                default: break
                }

                records.add(index % 11 == 5 ? deformedAt(center) : boxAt(center))
            }

            var tree:  InstanceTree
            var dirty: DirtyRecords
            dirty.markAll()
            tree.update(records.toSlice(), ref dirty)
            requireTree(ref tree, records.toSlice())
        }
    }
}

// Slots the tree leaves out come and go at the end of the table without a new build. One it holds
// builds it again when it arrives, takes the place of one it left out, or goes.
#test
{
    var records: Array!{CullRecord}
    for index in 300
    {
        records.add(boxAt({cast(f32, index % 20), cast(f32, index / 20), 0}))
    }

    var tree:  InstanceTree
    var dirty: DirtyRecords
    dirty.markAll()
    tree.update(records.toSlice(), ref dirty)
    clean(ref dirty)
    clean(ref tree.dirty)
    let built = tree.generation

    // Deformed and free slots at the end, one more a frame.
    for index in 5
    {
        records.add(index % 2 ? CullRecord{mesh: NoMesh} : deformedAt({1000, 0, 0}))
        dirty.mark(records.count - 1)
        tree.update(records.toSlice(), ref dirty)
        clean(ref dirty)
        Swag.require(tree.generation == built and tree.dirty.isClean(), "an excluded slot built the tree again")
        requireTree(ref tree, records.toSlice())
    }

    records.resize(302)
    tree.update(records.toSlice(), ref dirty)
    Swag.require(tree.generation == built and tree.dirty.isClean() and tree.leafOf.count == 302)

    // A slot moves as another one arrives: only its box and those above it change.
    records.add(deformedAt({}))
    records[7].center.z = 0.1
    dirty.mark(302)
    dirty.mark(7)
    tree.update(records.toSlice(), ref dirty)
    clean(ref dirty)
    Swag.require(tree.generation == built and not tree.dirty.whole and tree.dirty.indices.count == tree.levels)

    // The excluded slot becomes one the tree holds, then an arriving one is, then they go.
    records[302] = boxAt({3, 3, 0})
    dirty.mark(302)
    tree.update(records.toSlice(), ref dirty)
    clean(ref dirty)
    Swag.require(tree.generation == built + 1)
    requireTree(ref tree, records.toSlice())

    records.add(boxAt({4, 4, 0}))
    dirty.mark(303)
    tree.update(records.toSlice(), ref dirty)
    clean(ref dirty)
    Swag.require(tree.generation == built + 2)
    requireTree(ref tree, records.toSlice())

    records.resize(302)
    tree.update(records.toSlice(), ref dirty)
    Swag.require(tree.generation == built + 3)
    requireTree(ref tree, records.toSlice())
}

// Swapping two compact leaves can double the traversal work without growing either leaf.
#test
{
    const Leaf = InstanceTree.Fanout
    const Branch = Leaf * Leaf
    var records: Array!{CullRecord}
    for slot in 2 * Branch
    {
        let x = cast(f32, (slot / Leaf) % Leaf) * 0.125
        records.add(boxAt({x + (slot < Branch ? -500 : 500), 0, 0}))
    }

    var tree: InstanceTree
    var dirty: DirtyRecords
    dirty.markAll()
    tree.update(records.toSlice(), ref dirty)
    clean(ref dirty)
    let built = tree.generation

    for offset in Leaf
    {
        records[offset].center.y += 0.125
        dirty.mark(offset)
    }

    tree.update(records.toSlice(), ref dirty)
    clean(ref dirty)
    Swag.require(tree.generation == built, "ordinary motion rebuilt the hierarchy")

    // Every leaf is named many times by a dense edit. Refit all levels repeatedly,
    // including the root, without changing the structure or losing any bounds.
    for _ in 3
    {
        for ref record, slot in records
        {
            record.center.y += 0.125
            dirty.mark(slot)
            if slot % 7 == 0
            {
                dirty.mark(slot)
            }
        }

        tree.update(records.toSlice(), ref dirty)
        clean(ref dirty)
        Swag.require(tree.generation == built, "dense motion rebuilt the hierarchy")
        requireTree(ref tree, records.toSlice())
    }

    for offset in Leaf
    {
        records[offset].center.x += 1000
        records[Branch + offset].center.x -= 1000
        dirty.mark(offset)
        dirty.mark(Branch + offset)
    }

    tree.update(records.toSlice(), ref dirty)
    Swag.require(tree.generation == built + 1, "two widened internal bounds kept the old hierarchy")
    requireTree(ref tree, records.toSlice())
    clean(ref dirty)

    // Removing and restoring placements in the same leaf only refits the existing boxes.
    for offset in 16
    {
        let saved = records[offset]
        records[offset].mesh = NoMesh
        dirty.mark(offset)
        tree.update(records.toSlice(), ref dirty)
        clean(ref dirty)
        records[offset] = saved
        dirty.mark(offset)
        tree.update(records.toSlice(), ref dirty)
        clean(ref dirty)
    }

    Swag.require(tree.generation == built + 1)
    requireTree(ref tree, records.toSlice())
}

// A few slots more or less leave the visibility words of the nodes where they were.
#test
{
    Swag.require(GpuCulling.nodeVisibility(1) == 1024 and GpuCulling.nodeVisibility(1024) == 1024)
    Swag.require(GpuCulling.nodeVisibility(1025) == 2048 and GpuCulling.nodeVisibility(0) == 0)
}
