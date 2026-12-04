#global export
#global namespace Slice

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
private func(T, Order: SortOrder) precedes(x, y: T, compare: func||(T, T)->s32)->bool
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

// Sorts in place with an insertion sort: quadratic, but the cheapest choice for a short range.
private func(T, Order: SortOrder) insertionSort(values: [..] T, compare: func||(T, T)->s32)
{
    var buffer = values.buffer
    let count  = values.count

    // A plain value is lifted out once and the larger ones shift up into its hole; a value with
    // a lifecycle moves only through swaps.
    #static if Reflection.isPod(T)
    {
        for var i = 1_u64; i < count; i += 1
        {
            let value = buffer[i]
            var j     = i
            while j > 0 and precedes!{T, Order}(value, buffer[j - 1], compare)
            {
                buffer[j] = buffer[j - 1]
                j         -= 1
            }

            buffer[j] = value
        }
    }
    else
    {
        for var i = 1_u64; i < count; i += 1
        {
            for var j = i; j > 0 and precedes!{T, Order}(buffer[j], buffer[j - 1], compare); j -= 1
            {
                swap(&buffer[j], &buffer[j - 1])
            }
        }
    }
}

// Sorts in place with a median-of-three quick sort that recurses only into the smaller partition.
private func(T, Order: SortOrder) quickSort(values: [..] T, compare: func||(T, T)->s32)
{
    let count = cast(s64, values.count)
    if count == 0
    {
        return
    }

    var begin  = 0_s64
    var end    = count - 1
    var buffer = values.buffer

    for
    {
        // A short range is cheaper to finish with an insertion sort.
        if end - begin <= 10
        {
            insertionSort!{T, Order}(Swag.makeSlice(buffer + begin, (end - begin) + 1), compare)
            return
        }

        // Order the endpoints and midpoint, then place their median at 'begin'.
        // This avoids quadratic partitioning of sorted or reversed input.
        let mid = begin + (end - begin) / 2
        if precedes!{T, Order}(buffer[mid], buffer[begin], compare)
        {
            swap(&buffer[mid], &buffer[begin])
        }

        if precedes!{T, Order}(buffer[end], buffer[begin], compare)
        {
            swap(&buffer[end], &buffer[begin])
        }

        if precedes!{T, Order}(buffer[end], buffer[mid], compare)
        {
            swap(&buffer[end], &buffer[mid])
        }

        swap(&buffer[begin], &buffer[mid])

        // Stop both scans on equal values so duplicates split across the two partitions. Neither
        // scan needs a bound: the upward one stops at the latest on the largest of the three at
        // 'end', then on the value the last swap moved up, and the downward one on the pivot.
        let pivot = begin
        var low   = begin
        var high  = end + 1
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

            swap(&buffer[low], &buffer[high])
        }

        // Move the pivot between the two partitions.
        swap(&buffer[pivot], &buffer[high])

        // Recursing only into the smaller partition bounds the recursion depth to a logarithm of the count.
        let leftSpan  = (high - 1) - begin
        let rightSpan = end - (high + 1)
        if leftSpan > 0 and rightSpan > 0
        {
            var first, last: s64
            if leftSpan <= rightSpan
            {
                first = begin
                last  = high - 1
                begin = high + 1
            }
            else
            {
                first = high + 1
                last  = end
                end   = high - 1
            }

            quickSort!{T, Order}(Swag.makeSlice(buffer + first, (last - first) + 1), compare)
        }
        else if leftSpan > 0
        {
            end = high - 1
        }
        else if rightSpan > 0
        {
            begin = high + 1
        }
        else
        {
            break
        }
    }
}

// Sorts in place in `Order`: an insertion sort for a short range, a quick sort otherwise.
private func(T, Order: SortOrder) sortIn(values: [..] T, compare: func||(T, T)->s32)
{
    if values.count <= 10
    {
        insertionSort!{T, Order}(values, compare)
    }
    else
    {
        quickSort!{T, Order}(values, compare)
    }
}

// Sorts the slice in place, in ascending order or in descending order when `descending` is true.
//
// Short slices use an insertion sort and longer ones a quick sort. The sort is not stable: equal
// elements can change their relative order.
func(T) sort(values: [..] T, descending = false)
    where Reflection.canCompare(T)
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
func(T) sort(values: [..] T, compare: func||(T, T)->s32)
{
    Swag.assert(compare != null)
    sortIn!{T, SortOrder.Compare}(values, compare)
}

// Returns whether the slice is in ascending order.
func(T) isSorted(values: const [..] T)->bool
    where Reflection.canCompare(T)
{
    return isSorted(values, func(x, y: T)->s32 => x <=> y)
}

// Returns whether the slice is in the order defined by `compare`.
//
// The slice is sorted when `compare` returns no positive value for any two adjacent elements.
func(T) isSorted(values: const [..] T, compare: func||(T, T)->s32)->bool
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
