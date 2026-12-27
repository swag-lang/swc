#global internal

using Core, Core.Math, Swag

// A node of a bounding volume hierarchy as the shaders read it: 32 bytes.
public struct BvhNode
{
    public lo:    Vector3
    public first: u32     // First item of a leaf; for an inner node, its left child, which the right one follows.
    public hi:    Vector3
    public count: u32     // Items of a leaf; zero for an inner node.
}

// Items a leaf of a hierarchy holds at most, and the depth at which a branch stops splitting.
const BvhLeafItems = 4_u64
const BvhMaxDepth  = 40_u32

// Returns component `axis` of `v`.
public func axisOf(v: Vector3, axis: u32)->f32 => axis == 0 ? v.x : (axis == 1 ? v.y : v.z)

// Returns the surface area of a non-empty box, the cost measure of the hierarchy.
public func boxArea(box: Bounds)->f32
{
    if box.isEmpty()
    {
        return 0
    }

    let size = box.size()
    return 2 * (size.x * size.y + size.y * size.z + size.z * size.x)
}

// Builds a bounding volume hierarchy over `boxes`, appending its nodes to `nodes`, and returns
// the index of its root.
//
// Splits are chosen by the surface area heuristic over twelve bins of the centers along the
// longest axis of their box (Wald 2007). `order` receives the item indices in leaf order; a
// leaf's `first` is `base` plus its first position in `order`. Node indices count from the start
// of `nodes`, so several hierarchies can share one array.
public func buildBvh(boxes: [..] const Bounds, base: u32, nodes: *Array!{BvhNode}, order: *Array!{u32})->u32
    where ends nodes
    where ends order
{
    const Bins   = 12_u64
    const Splits = Bins - 1

    struct Task
    {
        node:  u32
        start: u64
        end:   u64
        depth: u32
    }

    order.clear()
    order.reserve(Math.max(boxes.count, 1))
    for index in boxes.count
    {
        order.add(cast(u32, index))
    }

    var smallBins: [64] u8
    var largeBins: Array!{u8}
    var itemBins = Swag.makeSlice(ref smallBins[0], smallBins.count)
    if boxes.count > smallBins.count
    {
        largeBins.resize(boxes.count)
        itemBins = largeBins.toSlice()
    }

    let root = cast(u32, nodes.count)
    nodes.add(BvhNode{})

    // Depth first, the pending tasks are at most one per level plus one.
    var tasks: [BvhMaxDepth + 2] Task
    var pending = 1_u64
    tasks[0] = Task{root, 0, boxes.count, 0}
    while pending
    {
        pending -= 1
        let task  = tasks[pending]
        let count = task.end - task.start
        let leaf  = count <= BvhLeafItems or task.depth >= BvhMaxDepth
        var bounds, centers: Bounds
        for i in task.start until task.end
        {
            let box = boxes[order[i]]
            bounds.add(box)
            if not leaf
            {
                centers.add(box.center())
            }
        }

        let node = ref nodes[task.node]
        node.lo    = bounds.isEmpty() ? Vector3{1, 1, 1} : bounds.min
        node.hi    = bounds.isEmpty() ? Vector3{-1, -1, -1} : bounds.max
        node.first = base + cast(u32, task.start)
        node.count = cast(u32, count)
        if leaf
        {
            continue
        }

        let extent = centers.size()
        var axis   = 0_u32
        if extent.y > extent.x and extent.y >= extent.z
        {
            axis = 1
        }
        else if extent.z > extent.x and extent.z > extent.y
        {
            axis = 2
        }

        let low   = axisOf(centers.min, axis)
        let width = axisOf(extent, axis)
        var split = task.start + count / 2
        if width > 0
        {
            func binOf(center: Vector3, axis: u32, low, width: f32)->u64
            {
                return Math.min(cast(u64, (axisOf(center, axis) - low) / width * Bins), Bins - 1)
            }

            var binBoxes:  [Bins] Bounds
            var binCounts: [Bins] u64
            for i in task.start until task.end
            {
                let box = boxes[order[i]]
                let bin = binOf(box.center(), axis, low, width)
                itemBins[i] = cast(u8, bin)
                binBoxes[bin].add(box)
                binCounts[bin] += 1
            }

            // Cost of each split after bin `k`: area times items on each side.
            var leftAreas:  [Splits] f32
            var leftCounts: [Splits] u64
            var running:    Bounds
            var seen = 0_u64
            for k in Splits
            {
                running.add(binBoxes[k])
                seen          += binCounts[k]
                leftAreas[k]  = boxArea(running)
                leftCounts[k] = seen
            }

            var best       = Swag.F32.Max
            var bestBin    = Bins
            var right: Bounds
            var rightCount = 0_u64
            for k in reversed(Splits)
            {
                right.add(binBoxes[k + 1])
                rightCount += binCounts[k + 1]
                if leftCounts[k] == 0 or rightCount == 0
                {
                    continue
                }

                let cost = leftAreas[k] * cast(f32, leftCounts[k]) + boxArea(right) * cast(f32, rightCount)
                if cost < best
                {
                    best    = cost
                    bestBin = k
                }
            }

            if bestBin < Bins
            {
                // A leaf is kept when no split is cheaper than testing every item.
                if count <= 16 and best >= boxArea(bounds) * cast(f32, count)
                {
                    continue
                }

                // Reuse the bin labels computed for this split. The finished suffix is no
                // longer visited, so only the bin of the swapped-in item needs to be copied.
                let pivot = cast(u8, bestBin)
                var i     = task.start
                var j     = task.end
                while i < j
                {
                    if itemBins[i] <= pivot
                    {
                        i += 1
                    }
                    else
                    {
                        j -= 1
                        let swapped = order[i]
                        order[i]    = order[j]
                        order[j]    = swapped
                        itemBins[i] = itemBins[j]
                    }
                }

                split = i
            }
        }

        if split == task.start or split == task.end
        {
            split = task.start + count / 2
        }

        let left = cast(u32, nodes.count)
        nodes.add(BvhNode{})
        nodes.add(BvhNode{})
        nodes[task.node].first = left
        nodes[task.node].count = 0
        tasks[pending]         = Task{left + 1, split, task.end, task.depth + 1}
        tasks[pending + 1]     = Task{left, task.start, split, task.depth + 1}
        pending                += 2
    }

    return root
}
