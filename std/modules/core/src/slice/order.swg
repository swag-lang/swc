#global #[Swag.StrictSafety]
#global export
#global namespace Slice

using Core.Math

// Returns the smallest element and its index.
//
// When several elements are the smallest, the first one is returned. The slice must not be empty.
func min!{T}(values: [..] const T)->struct { value: T, index: u64 }
{
    Swag.assert(values.count > 0, "cannot get the minimum of an empty slice")
    var result: #returntype
    result.value = values[0]
    result.index = 0
    for i in 1 until values.count
    {
        if values[i] < result.value
        {
            result.value = values[i]
            result.index = i
        }
    }

    return result
}

// Returns the greatest element and its index.
//
// When several elements are the greatest, the first one is returned. The slice must not be empty.
func max!{T}(values: [..] const T)->struct { value: T, index: u64 }
{
    Swag.assert(values.count > 0, "cannot get the maximum of an empty slice")
    var result: #returntype
    result.value = values[0]
    result.index = 0
    for i in 1 until values.count
    {
        if values[i] > result.value
        {
            result.value = values[i]
            result.index = i
        }
    }

    return result
}

// Reverses the order of the elements in place.
func reverse!{T}(values: [..] T)
    where drops T
{
    if values.count <= 1
    {
        return
    }

    var i = 0_u64
    var j = values.count - 1
    while i < j
    {
        swap(ref values[i], ref values[j])
        i += 1
        j -= 1
    }
}

// Rearranges the elements into the next permutation in lexicographic order.
//
// Returns false, leaving the slice unchanged, when it already holds the last permutation, which is
// the descending order. Starting from ascending order and calling it until it returns false visits
// every distinct permutation once.
func nextPermutation!{T}(values: [..] T)->bool
    where drops T
{
    let count = values.count
    if count < 2
    {
        return false
    }

    var pivot = count - 2
    while values[pivot] >= values[pivot + 1]
    {
        if not pivot
        {
            return false
        }

        pivot -= 1
    }

    var successor = count - 1
    while values[successor] <= values[pivot]
    {
        successor -= 1
    }

    swap(ref values[pivot], ref values[successor])
    if pivot + 1 != count - 1
    {
        reverse(values[pivot + 1 to count - 1])
    }

    return true
}
