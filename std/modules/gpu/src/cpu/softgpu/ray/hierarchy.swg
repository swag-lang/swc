#global #[Swag.StrictSafety]
#global public
#global namespace SoftGpu.Ray

// The results must not depend on the optimizer, and a value that is not a number must stay one.
#global #[Swag.StrictFloat]

using Core, Swag

// Levels of a [[Gpu.SoftGpu.Ray.Hierarchy]] that a ray query can walk, the root included.
const MaxLevels = 48_u32

// An axis-aligned box, empty until a point is added.
struct Box
{
    public
    {
        lo: [3] f32 = [Swag.F32.Max, Swag.F32.Max, Swag.F32.Max]        // Smallest corner.
        hi: [3] f32 = [-Swag.F32.Max, -Swag.F32.Max, -Swag.F32.Max]     // Largest corner.
    }
}

impl Box
{
    // Reports whether the box holds no point.
    mtd const isEmpty()->bool => .lo[0] > .hi[0]

    // Grows the box so that it contains `point`.
    mtd add(point: [3] f32)
    {
        for axis in 3
        {
            .lo[axis] = Math.min(.lo[axis], point[axis])
            .hi[axis] = Math.max(.hi[axis], point[axis])
        }
    }

    // Grows the box so that it contains `other`, which may be empty.
    mtd add(other: Box)
    {
        for axis in 3
        {
            .lo[axis] = Math.min(.lo[axis], other.lo[axis])
            .hi[axis] = Math.max(.hi[axis], other.hi[axis])
        }
    }
}

// A node of a [[Gpu.SoftGpu.Ray.Hierarchy]].
struct Node
{
    public
    {
        box:   Box     // Bounds of everything under the node.
        first: u32     // First position of a leaf in the order; for an inner node, its left child, which the right one follows.
        count: u32     // Items of a leaf; zero for an inner node.
    }
}

// Builds a hierarchy over boxes that are not empty.
//
// It appends the nodes to `nodes`, the root first and each child after its parent, on at most
// [[Gpu.SoftGpu.Ray.MaxLevels]] levels, and the indices of the boxes to `order`, in leaf order.
// SoftGpu leaves the choice of the splits to its client: they change how long a ray takes and the
// order in which a query meets its candidates, never the closest hit.
alias HierarchyBuilder = func([..] const Box, *Array!{Node}, *Array!{u32})

// A bounding volume hierarchy over the items of an acceleration structure.
//
// An item whose box is empty is inactive: no ray meets it.
struct Hierarchy
{
    nodes: Array!{Node}
    order: Array!{u32}
}

impl Hierarchy
{
    // Builds the hierarchy over `boxes`, one per item.
    mtd build(boxes: [..] const Box, builder: HierarchyBuilder)
        where ends .nodes
        where ends .order
    {
        .nodes.clear()
        .order.clear()
        var active: Array!{Box}
        var items:  Array!{u32}
        for box, index in boxes where not box.isEmpty()
        {
            active.add(deref box)
            items.add(cast(u32, index))
        }

        if active.isEmpty()
        {
            return
        }

        builder(active.toSlice(), ref .nodes, ref .order)
        for ref item in .order
        {
            deref item = items[deref item]
        }
    }

    // Moves the nodes to new `boxes` of the same items. The hierarchy is built again when an item
    // became active or inactive.
    mtd update(boxes: [..] const Box, builder: HierarchyBuilder)
        where ends .nodes
        where ends .order
    {
        var active = 0_u64
        for box in boxes where not box.isEmpty()
        {
            active += 1
        }

        var same = active == .order.count
        for item in .order
        {
            same = same and item < boxes.count and not boxes[item].isEmpty()
        }

        if not same
        {
            .build(boxes, builder)
            return
        }

        // Children follow their parent, so the last nodes come first.
        for index in reversed(.nodes.count)
        {
            let node = ref .nodes[index]
            var box: Box
            if node.count
            {
                for position in node.first until node.first + node.count
                {
                    box.add(boxes[.order[position]])
                }
            }
            else
            {
                box = .nodes[node.first].box
                box.add(.nodes[node.first + 1].box)
            }

            node.box = box
        }
    }

    // Returns the box of every active item, empty without any.
    mtd const bounds()->Box => .nodes.isEmpty() ? Box{} : .nodes[0].box
}
