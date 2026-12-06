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

// Partitions in place with a median-of-three quick sort that recurses only into the smaller
// partition, and leaves every range of `InsertionRun` values or fewer unsorted. Every value of
// such a range is no smaller than any value before the range, and no greater than any after it.
private func quickSort!{T, Order: SortOrder}(values: [..] T, compare: func||(T, T)->s32)
{
    var begin  = 0_s64
    var end    = cast(s64, values.count) - 1
    var buffer = values.buffer

    for
    {
        // A short range is left to the final insertion pass.
        if end - begin < cast(s64, InsertionRun)
        {
            return
        }

        // Order the endpoints and midpoint, then place their median at 'begin'.
        // This avoids quadratic partitioning of sorted or reversed input.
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

        swap(ref buffer[begin], ref buffer[mid])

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

            swap(ref buffer[low], ref buffer[high])
        }

        // Move the pivot between the two partitions.
        swap(ref buffer[pivot], ref buffer[high])

        // Recursing only into the smaller partition bounds the recursion depth to a logarithm of the count.
        if (high - begin) <= (end - high)
        {
            quickSort!{T, Order}(Swag.makeSlice(buffer + begin, cast(u64, high - begin)), compare)
            begin = high + 1
        }
        else
        {
            quickSort!{T, Order}(Swag.makeSlice(buffer + high + 1, cast(u64, end - high)), compare)
            end = high - 1
        }
    }
}

// Sorts in place in `Order`. A long slice is partitioned by a quick sort into short unsorted
// ranges, then finished by one insertion pass: the first `InsertionRun` values with a bound,
// since they hold the smallest one, and the rest without.
private func sortIn!{T, Order: SortOrder}(values: [..] T, compare: func||(T, T)->s32)
{
    if values.count <= InsertionRun
    {
        insertionSort!{T, Order, true}(values, 1, compare)
        return
    }

    quickSort!{T, Order}(values, compare)
    insertionSort!{T, Order, true}(Swag.makeSlice(values.buffer, InsertionRun), 1, compare)
    insertionSort!{T, Order, false}(values, InsertionRun, compare)
}

// Sorts the slice in place, in ascending order or in descending order when `descending` is true.
//
// Short slices use an insertion sort and longer ones a quick sort finished by an insertion
// pass. The sort is not stable: equal elements can change their relative order.
func sort!{T}(values: [..] T, descending = false)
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
func sort!{T}(values: [..] T, compare: func||(T, T)->s32)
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
