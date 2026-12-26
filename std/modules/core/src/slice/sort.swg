#global export
#global namespace Slice

using Swag

// The comparison a sort applies: the caller's function, or the natural order of the values.
private enum SortOrder
{
    Compare
    Ascending
    Descending
}

// Returns whether `x` must come before `y`. A natural order compares the values in place, where
// the comparison inlines into the sort; only `Compare` calls the caller's function.
#[Swag.Inline]
private func precedes!{T, Order: SortOrder}(x, y: T, compare: func||(T, T)->s32)->bool
{
    #static if Order == SortOrder.Ascending
    {
        return (x <=> y) < 0
    }
    else if Order == SortOrder.Descending
    {
        return (y <=> x) < 0
    }
    else
    {
        return compare(x, y) < 0
    }
}

// The length of a range the quick sort leaves for the final insertion pass.
private const InsertionRun = 16_u64

// Sorts in place with an insertion sort, assuming the values before `first` are already ordered:
// quadratic, but the cheapest choice for a short range or a nearly sorted one. Without `Guarded`,
// a value no greater than any after it lies before each value to insert, so the shift loop stops
// on it without testing the index.
private func insertionSort!{T, Order: SortOrder, Guarded: bool}(values: [..] T, first: u64, compare: func||(T, T)->s32)
    where drops T
{
    var buffer = values.buffer
    let count  = values.count

    // Each value is lifted out once and the larger ones shift up into its hole. Relocation moves
    // the bits of a value with a lifecycle without copying or dropping it.
    for var i = first; i < count; i += 1
    {
        var value = #relocate buffer[i]
        var j     = i
        #static if Guarded
        {
            while j > 0 and precedes!{T, Order}(value, buffer[j - 1], compare)
            {
                buffer[j] = #relocate buffer[j - 1]
                j         -= 1
            }
        }
        else
        {
            while precedes!{T, Order}(value, buffer[j - 1], compare)
            {
                buffer[j] = #relocate buffer[j - 1]
                j         -= 1
            }
        }

        buffer[j] = #relocate value
    }
}

// Restores the heap order below one root. The later child in the sort order rises first.
private func siftDown!{T, Order: SortOrder}(values: [..] T, start: u64, compare: func||(T, T)->s32)
    where drops T
{
    var root = start
    while root < values.count / 2
    {
        var child = root * 2 + 1
        if child + 1 < values.count and precedes!{T, Order}(values[child], values[child + 1], compare)
        {
            child += 1
        }

        if not precedes!{T, Order}(values[root], values[child], compare)
        {
            return
        }

        swap(ref values[root], ref values[child])
        root = child
    }
}

// Sorts the remaining range in place when successive quicksort pivots have been unbalanced.
private func heapSort!{T, Order: SortOrder}(values: [..] T, compare: func||(T, T)->s32)
    where drops T
{
    for root in reversed(values.count / 2)
    {
        siftDown!{T, Order}(values, root, compare)
    }

    for end in reversed(values.count) where end > 0
    {
        swap(ref values[0], ref values[end])
        siftDown!{T, Order}(values[until end], 0, compare)
    }
}

// Partitions in place with a median-of-three quicksort. The recursion visits the smaller
// partition first. Short ranges are left for the final insertion pass.
private func quickSort!{T, Order: SortOrder}(values: [..] T, depth: u64, compare: func||(T, T)->s32)
    where drops T
{
    var begin     = 0_s64
    var end       = cast(s64, values.count) - 1
    var buffer    = values.buffer
    var remaining = depth

    for
    {
        // A short range is left to the final insertion pass.
        if end - begin < cast(s64, InsertionRun)
        {
            return
        }

        // Limit partition work along each path, including the larger side visited by this loop.
        if remaining == 0
        {
            heapSort!{T, Order}(Swag.makeSlice(buffer + begin, cast(u64, end - begin + 1)), compare)
            return
        }

        remaining -= 1

        // Keep the sampled extremes at the ends. Moving the median next to the upper
        // extreme keeps the lower extreme at the start of the left partition.
        let mid = begin + (end - begin) / 2
        if precedes!{T, Order}(buffer[mid], buffer[begin], compare)
        {
            swap(ref buffer[mid], ref buffer[begin])
        }

        if precedes!{T, Order}(buffer[end], buffer[begin], compare)
        {
            swap(ref buffer[end], ref buffer[begin])
        }

        if precedes!{T, Order}(buffer[end], buffer[mid], compare)
        {
            swap(ref buffer[end], ref buffer[mid])
        }

        let pivot = end - 1
        swap(ref buffer[mid], ref buffer[pivot])

        // The pivot stops the upward scan, and the lower extreme stops the downward scan.
        // Both scans also stop on equal values so duplicates split across the two partitions.
        var low  = begin
        var high = pivot
        for
        {
            low += 1
            while precedes!{T, Order}(buffer[low], buffer[pivot], compare)
            {
                low += 1
            }

            high -= 1
            while precedes!{T, Order}(buffer[pivot], buffer[high], compare)
            {
                high -= 1
            }

            if low >= high
            {
                break
            }

            swap(ref buffer[low], ref buffer[high])
        }

        if low != pivot
        {
            swap(ref buffer[pivot], ref buffer[low])
        }

        // Recursing only into the smaller partition bounds the stack even if every pivot is poor.
        let leftCount  = low - begin
        let rightCount = end - low
        if leftCount <= rightCount
        {
            quickSort!{T, Order}(Swag.makeSlice(buffer + begin, cast(u64, leftCount)), remaining, compare)
            begin = low + 1
        }
        else
        {
            quickSort!{T, Order}(Swag.makeSlice(buffer + low + 1, cast(u64, rightCount)), remaining, compare)
            end = low - 1
        }
    }
}

// Partitions a long slice into short unsorted or heap-sorted ranges. A final insertion pass
// sorts the short ranges. Sorting the first `InsertionRun` values with a bound places the
// smallest one at the start, where it stops the later shifts.
private func sortIn!{T, Order: SortOrder}(values: [..] T, compare: func||(T, T)->s32)
    where drops T
{
    if values.count <= InsertionRun
    {
        insertionSort!{T, Order, true}(values, 1, compare)
        return
    }

    let depth = 2 * (63 - Math.leadingZeros(values.count))
    quickSort!{T, Order}(values, depth, compare)
    insertionSort!{T, Order, true}(Swag.makeSlice(values.buffer, InsertionRun), 1, compare)
    insertionSort!{T, Order, false}(values, InsertionRun, compare)
}

// Sorts the slice in place, in ascending order or in descending order when `descending` is true.
//
// Sorting takes at most `O(n log n)` comparisons and can change the relative order of equal elements.
func sort!{T}(values: [..] T, descending = false)
    where Reflection.canCompare(T)
    where values keeps values
    where drops T
{
    // A natural order compares the values in place; its function only names the same order.
    if descending
    {
        sortIn!{T, SortOrder.Descending}(values, func(x, y: T)->s32 => y <=> x)
    }
    else
    {
        sortIn!{T, SortOrder.Ascending}(values, func(x, y: T)->s32 => x <=> y)
    }
}

// Sorts the slice in place in the order defined by `compare`.
//
// `compare` returns a negative value when its first argument must come before the second, zero
// when both are equivalent, and a positive value otherwise.
func sort!{T}(values: [..] T, compare: func||(T, T)->s32)
    where drops T
{
    Swag.assert(compare != null)
    sortIn!{T, SortOrder.Compare}(values, compare)
}

// Returns whether the slice is in ascending order.
func isSorted!{T}(values: [..] const T)->bool
    where Reflection.canCompare(T)
{
    return isSorted(values, func(x, y: T)->s32 => x <=> y)
}

// Returns whether the slice is in the order defined by `compare`.
//
// The slice is sorted when `compare` returns no positive value for any two adjacent elements.
func isSorted!{T}(values: [..] const T, compare: func||(T, T)->s32)->bool
{
    Swag.assert(compare != null)
    if values.count <= 1
    {
        return true
    }

    for i in values.count - 1 where compare(values[i], values[i + 1]) > 0
    {
        return false
    }

    return true
}
