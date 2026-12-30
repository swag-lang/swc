#global export
#global namespace Slice

using Core.Math

// Applies `action` to the address of every element.
#[Swag.Inline]
func forEachMutable!{T}(values: [..] T, action: func||(*T))
{
    for ref value in values
    {
        action(value)
    }
}

// Returns an array holding the result of `transform` for every element, in order.
func map!{T, R}(values: [..] const T, transform: func||(T)->R)->Array!{R}
    where result from values
    where result from transform
    where drops R
{
    var result: #returntype
    for v in values
    {
        result.add(transform(v))
    }

    return result
}

// Folds the elements from left to right into one value with `combine`.
//
// The first element is the initial accumulator, and `combine` receives the accumulator and the
// next element. The slice must not be empty.
func reduce!{T}(values: [..] const T, combine: func||(T, T)->T)->T
    where result from values
    where result from combine
    where drops T
{
    Swag.assert(values.count > 0, "cannot reduce an empty slice")
    var result = values[0]
    for i in 1 until values.count
    {
        result = combine(result, values[i])
    }

    return result
}

// Combines elements from left to right, starting with `initial`.
//
// An empty slice returns `initial` unchanged. The accumulator may have a different type from the elements.
func fold!{T, A}(values: [..] const T, initial: A, combine: func||(A, T)->A)->A
    where result from values
    where result from initial
    where result from combine
    where drops A
{
    var result = initial
    for value in values
    {
        result = combine(result, value)
    }

    return result
}

// Returns whether `predicate` holds for every element.
//
// Returns true for an empty slice.
func allOf!{T}(values: [..] const T, predicate: func||(T)->bool)->bool
{
    for v in values where not predicate(v)
    {
        return false
    }

    return true
}

// Returns whether `predicate` holds for at least one element.
//
// Returns false for an empty slice.
func anyOf!{T}(values: [..] const T, predicate: func||(T)->bool)->bool
{
    for v in values where predicate(v)
    {
        return true
    }

    return false
}

// Returns whether `predicate` holds for no element.
//
// Returns true for an empty slice.
func noneOf!{T}(values: [..] const T, predicate: func||(T)->bool)->bool
{
    for v in values where predicate(v)
    {
        return false
    }

    return true
}
