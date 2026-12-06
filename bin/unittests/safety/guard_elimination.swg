#global private
// Exercise emitted bounds guards even for indices known to the static analyzer.
#global #[Swag.Sanity(.BoundCheck, false)]

// A guard the optimizer proves can never fire is removed, and so is one that repeats a test
// an earlier guard already made. These cases stand on both sides of each proof: the guard
// that is gone must leave the right value, and the one that only looks alike must still fire.

const M32 = 0xFFFFFFFF_u64

#[Swag.NoInline]
func opaqueU32(v: u32)->u32 => v

#[Swag.NoInline]
func opaqueU64(v: u64)->u64 => v

// The sum of two 32-bit values held in 64 bits never carries, and its low half always fits.
#[Swag.Safety(.Overflow, true)]
func addWrapping(left, right: u32)->u32 => cast(u32, ((cast(u64, left) + right) & M32))

#test
{
    Swag.require(addWrapping(opaqueU32(0xFFFFFFFF), opaqueU32(0xFFFFFFFF)) == 0xFFFFFFFE)
    Swag.require(addWrapping(opaqueU32(0xFFFFFFFF), opaqueU32(1)) == 0)
    Swag.require(addWrapping(opaqueU32(7), opaqueU32(9)) == 16)
}

// Without the mask the same sum reaches 33 bits: the conversion still has to be checked.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func addNarrowing(left, right: u32)->u32
    {
        return cast(u32, (cast(u64, left) + right))     // swc-expected-error {{safety_err_runtime}}
    }

    Swag.require(addNarrowing(opaqueU32(7), opaqueU32(9)) == 16)
    discard addNarrowing(opaqueU32(0xFFFFFFFF), opaqueU32(1))
}

// One operand with no bound keeps the carry possible. The operand is read from a global
// so that the call cannot be folded into a compile-time error.
var g_Wide = Swag.U64.Max

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addWide(left: u32, right: u64)->u64
    {
        return cast(u64, left) + right     // swc-expected-error {{safety_err_runtime}}
    }

    Swag.require(addWide(opaqueU32(1), opaqueU64(2)) == 3)
    discard addWide(opaqueU32(1), g_Wide)
}

// A running total is bounded by nothing, whatever the width of what it accumulates.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func accumulate(start: u64, bytes: [4] u8)->u64
    {
        var total = start
        for value in bytes
        {
            total += value     // swc-expected-error {{safety_err_runtime}}
        }
        return total
    }

    Swag.require(accumulate(opaqueU64(10), [1, 2, 3, 4]) == 20)
    discard accumulate(opaqueU64(Swag.U64.Max - 5), [1, 2, 3, 4])
}

// The same index tested three times in a row is tested once, and still guarded.
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func mix(values: *[4] u32, a, b: u64)
    {
        (deref values)[a] = (deref values)[a] + (deref values)[b]
        (deref values)[b] ^= (deref values)[a]
    }

    var values: [4] u32 = [1, 2, 3, 4]
    mix(ref values, opaqueU64(0), opaqueU64(3))
    Swag.require(values[0] == 5 and values[3] == 1)
}

// An index that changed between two accesses is a new test, not a repeated one.
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func readTwice(values: *[4] u32, first, second: u64)->u32
    {
        var index = first
        let head  = (deref values)[index]
        index = second
        return head + (deref values)[index]     // swc-expected-error {{safety_err_runtime}}
    }

    var values: [4] u32 = [1, 2, 3, 4]
    Swag.require(readTwice(ref values, opaqueU64(0), opaqueU64(3)) == 5)
    discard readTwice(ref values, opaqueU64(0), opaqueU64(4))
}

// A test the program wrote itself is not a guard: the access after it keeps its own.
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func readAfterTest(values: *[4] u32, index: u64)->u32
    {
        var extra = 0_u32
        if index < 4
        {
            extra = 1
        }
        return extra + (deref values)[index]     // swc-expected-error {{safety_err_runtime}}
    }

    var values: [4] u32 = [1, 2, 3, 4]
    Swag.require(readAfterTest(ref values, opaqueU64(2)) == 4)
    discard readAfterTest(ref values, opaqueU64(4))
}

#[Swag.NoInline]
func opaqueS64(v: s64)->s64 => v

// Two indices walking towards each other: 'i < j' leaves room for 'i + 1' below the
// maximum, and for 'j - 1' above the minimum, so neither update can overflow.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func meet(first, last: s64)->s64
    {
        var i     = first
        var j     = last
        var steps = 0_s64
        while i < j
        {
            i     += 1
            j     -= 1
            steps += 1
        }

        return steps
    }

    Swag.require(meet(opaqueS64(0), opaqueS64(9)) == 5)
    Swag.require(meet(opaqueS64(Swag.S64.Max - 3), opaqueS64(Swag.S64.Max)) == 2)
    Swag.require(meet(opaqueS64(Swag.S64.Min), opaqueS64(Swag.S64.Min + 3)) == 2)
}

// A tested non-zero value can lose one without borrowing.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func previous(value: u64)->u64
    {
        if value != 0
        {
            return value - 1
        }
        return 0
    }

    Swag.require(previous(opaqueU64(1)) == 0)
    Swag.require(previous(opaqueU64(0)) == 0)
}

// A value only known to differ from another constant can still borrow.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func previousUnlessFive(value: u64)->u64
    {
        if value != 5
        {
            return value - 1     // swc-expected-error {{safety_err_runtime}}
        }
        return 0
    }

    Swag.require(previousUnlessFive(opaqueU64(9)) == 8)
    discard previousUnlessFive(opaqueU64(0))
}

// Below a constant leaves only as much room as the constant does.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func bump(value: u8)->u8
    {
        if value < 200
        {
            return value + 55
        }
        return 0
    }

    Swag.require(bump(cast(u8, opaqueU32(199))) == 254)
    Swag.require(bump(cast(u8, opaqueU32(250))) == 0)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func bumpTooFar(value: u8)->u8
    {
        if value < 200
        {
            return value + 57     // swc-expected-error {{safety_err_runtime}}
        }
        return 0
    }

    Swag.require(bumpTooFar(cast(u8, opaqueU32(10))) == 67)
    discard bumpTooFar(cast(u8, opaqueU32(199)))
}

// 'i <= j' still lets 'i' reach the maximum, where 'i + 1' overflows.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func climb(first, last: s64)->s64
    {
        var i = first
        while i <= last
        {
            i += 1     // swc-expected-error {{safety_err_runtime}}
        }
        return i
    }

    Swag.require(climb(opaqueS64(0), opaqueS64(9)) == 10)
    discard climb(opaqueS64(Swag.S64.Max - 1), opaqueS64(Swag.S64.Max))
}

// The same index plus one, recomputed for a second access, is still one test, and still guarded.
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func pairNext(values: *[4] u64, i: u64)->u64
    {
        let first = (deref values)[i + 1]     // swc-expected-error {{safety_err_runtime}}
        (deref values)[i + 1] = first + 1
        return (deref values)[i + 1]
    }

    var values: [4] u64 = [1, 2, 3, 4]
    Swag.require(pairNext(ref values, opaqueU64(1)) == 4)
    discard pairNext(ref values, opaqueU64(3))
}
