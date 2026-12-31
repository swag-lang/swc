#global #[Swag.StrictSafety]
#global internal
#global #[Swag.StrictFloat]
#global namespace Viewers.Model.Unreal

using Core, Core.Math

// Equal keys are deliberately reordered. Both chart IDs and the order of the
// floating-point sums depend on the editor's partition and heap operations.
func orderLightmapKeys(keys: [..] u64)
{
    if keys.count > 1
    {
        let depth = cast(u32, Math.log(cast(f32, keys.count)) * 2)
        partitionLightmapKeys(keys, depth)
    }
}

private func partitionLightmapKeys(keys: [..] u64, depth: u32)
{
    if keys.count < 2
    {
        return
    }

    if not depth
    {
        heapOrderLightmapKeys(keys)
        return
    }

    if keys.count <= 8
    {
        var tail = keys.count - 1
        while tail
        {
            var largest = 0_u64
            for i in 1 until tail + 1 where lightmapKeyLess(keys[largest], keys[i])
            {
                largest = i
            }

            swap(ref keys[largest], ref keys[tail])
            tail -= 1
        }

        return
    }

    swap(ref keys[0], ref keys[keys.count / 2])
    let pivot = keys[0]
    var left  = 0_u64
    var right = keys.count
    for
    {
        left += 1
        while left < keys.count and not lightmapKeyLess(pivot, keys[left])
        {
            left += 1
        }

        right -= 1
        while right and not lightmapKeyLess(keys[right], pivot)
        {
            right -= 1
        }

        if left > right
        {
            break
        }

        swap(ref keys[left], ref keys[right])
    }

    swap(ref keys[0], ref keys[right])
    partitionLightmapKeys(keys[until right], depth - 1)
    partitionLightmapKeys(keys[left to], depth - 1)
}

private func heapOrderLightmapKeys(keys: [..] u64)
{
    var parent = (keys.count + 1) / 2
    while parent
    {
        parent -= 1
        siftLightmapKeys(keys, parent)
    }

    var tail = keys.count - 1
    while tail
    {
        swap(ref keys[0], ref keys[tail])
        siftLightmapKeys(keys[until tail], 0)
        tail -= 1
    }
}

private func siftLightmapKeys(keys: [..] u64, parent: u64)
{
    var index = parent
    var child = index * 2 + 1
    while child < keys.count
    {
        if child + 1 < keys.count and not lightmapKeyLess(keys[child + 1], keys[child])
        {
            child += 1
        }

        if not lightmapKeyLess(keys[index], keys[child])
        {
            break
        }

        swap(ref keys[index], ref keys[child])
        index = child
        child = index * 2 + 1
    }
}

#[Swag.Inline]
private func lightmapKeyLess(left, right: u64)->bool => (left >> 32) < (right >> 32)
