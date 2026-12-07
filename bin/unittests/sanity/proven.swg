#global private

// ---------------------------------------------------------------------------
// 'Swag.Proven' turns the named runtime checks on for one function and rejects
// it when a check of those classes is still in its generated code. The sound
// half below must stay silent in every build configuration; the fault half
// names the check no proof removed.
// ---------------------------------------------------------------------------

// The loop counter of a fixed array is in range by construction.
#[Swag.Proven(.BoundCheck)]
func provenLoopSum(values: [4] s32)->s32
{
    var total = 0
    for i in 4
    {
        total += values[i]
    }

    return total
}

// A bound the program tested itself decides the same test on the access.
#[Swag.Proven(.BoundCheck)]
func provenTestedRead(values: [..] const s32, index: u64)->s32
{
    if index >= values.count
    {
        return 0
    }

    return values[index]
}

// A class the attribute does not name keeps its ordinary guard.
#[Swag.Proven(.BoundCheck)]
func provenOtherClass(values: [4] s32, delta: s32)->s32 => values[0] + delta

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(provenLoopSum(values) == 10)
    Swag.require(provenTestedRead(values, 2) == 3)
    Swag.require(provenTestedRead(values, 4) == 0)
    Swag.require(provenOtherClass(values, 5) == 6)
}

// Nothing bounds the index.
#[Swag.Proven(.BoundCheck)]
func unprovenRead(values: [..] const s32, index: u64)->s32
{
    return values[index]     // swc-expected-error {{sanity_err_unproven_guard}}
}

// The test bounds another value than the one that indexes.
#[Swag.Proven(.BoundCheck)]
func unprovenOtherIndex(values: [..] const s32, index: u64, other: u64)->s32
{
    if other >= values.count
    {
        return 0
    }

    return values[index]     // swc-expected-error {{sanity_err_unproven_guard}}
}

// A sum of two unknown values can overflow.
#[Swag.Proven(.Overflow)]
func unprovenAdd(left: s32, right: s32)->s32
{
    return left + right     // swc-expected-error {{sanity_err_unproven_guard}}
}

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(unprovenRead(values, 1) == 2)
}

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(unprovenOtherIndex(values, 1, 0) == 2)
}

#test
{
    Swag.require(unprovenAdd(1, 2) == 3)
}
