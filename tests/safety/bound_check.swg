#global private
// These fixtures exercise runtime guards even when the bad index is statically provable.
#global #[Swag.Sanity(.BoundCheck, false)]

#[Swag.Safety(.BoundCheck, false)]
func boundCheckDisabled()->bool
{
    return #safety(Swag.SafetyWhat.BoundCheck)
}

#[Swag.Safety(.BoundCheck, true)]
func boundCheckEnabled()->bool
{
    return #safety(Swag.SafetyWhat.BoundCheck)
}

#test
{
    const cfg      = #run deref unwrap Swag.compiler().getBuildCfg()
    const expected = cfg.safetyGuards & Swag.SafetyWhat.BoundCheck ? true : false
    #assert(#safety(Swag.SafetyWhat.BoundCheck) == expected)
}

#test
{
    const value = #run boundCheckDisabled()
    #assert(value == false)
}

#test
{
    const value = #run boundCheckEnabled()
    #assert(value == true)
}

// Exercise index expressions through a function call too.
func opaqueIdx(v: u64)->u64
{
    return v
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func arrayBoundCheck()->s32
    {
        var values: [2] s32
        values[0] = 1
        values[1] = 2
        return values[opaqueIdx(2)]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run arrayBoundCheck()
    Swag.require(value == 0)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func sliceBoundCheck()->s32
    {
        var values: [2] s32
        values[0] = 1
        values[1] = 2
        var slice: [..] s32 = values
        return slice[opaqueIdx(2)]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run sliceBoundCheck()
    Swag.require(value == 0)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func stringBoundCheck()->u8
    {
        var text: string = "ab"
        return text[2]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run stringBoundCheck()
    Swag.require(value == 0)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func cstringBoundCheck()->u8
    {
        var text: const cstring = cast(const cstring, ("ab").buffer)
        return text[2]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run cstringBoundCheck()
    Swag.require(value == 0)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func multiArrayBoundCheck()->s32
    {
        var values: [2, 2] s32
        values[0, 0] = 1
        values[0, 1] = 2
        values[1, 0] = 3
        values[1, 1] = 4
        return values[1, opaqueIdx(2)]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run multiArrayBoundCheck()
    Swag.require(value == 0)
}

// Dynamic index: index value known only at runtime
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func arrayDynamicBoundCheck(idx: u64)->s32
    {
        var values: [2] s32
        values[0] = 10
        values[1] = 20
        return values[idx]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run arrayDynamicBoundCheck(2)
    Swag.require(value == 0)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func sliceDynamicBoundCheck(idx: u64)->s32
    {
        var values: [3] s32
        values[0] = 1
        values[1] = 2
        values[2] = 3
        var slice: [..] s32 = values
        return slice[idx]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run sliceDynamicBoundCheck(5)
    Swag.require(value == 0)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func stringDynamicBoundCheck(idx: u64)->u8
    {
        var text: string = "hello"
        return text[idx]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run stringDynamicBoundCheck(10)
    Swag.require(value == 0)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func multiArrayDynamicBoundCheck(i: u64, j: u64)->s32
    {
        var values: [2, 2] s32
        values[0, 0] = 1
        values[0, 1] = 2
        values[1, 0] = 3
        values[1, 1] = 4
        return values[i, j]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run multiArrayDynamicBoundCheck(2, 0)
    Swag.require(value == 0)
}

// Empty slice: any index is out of bounds at runtime
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func emptySliceBoundCheck()->s32
    {
        var values: [1] s32
        let slice:  [..] s32 = Swag.makeSlice(ref values[0], 0)
        return slice[0]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run emptySliceBoundCheck()
    Swag.require(value == 0)
}

#test
{
    #[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
    func readSigned(index: s64)
    {
        var values: [1] s32 = [0]
        discard values[index]
    }

    #[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
    func readUnsigned(index: u64)
    {
        var storage: [1] s32 = [0]
        let values = Swag.makeSlice(ref storage[0], 0)
        discard values[index]
    }

    let negative = Swag.catchPanic(func||() { readSigned(Swag.S64.Min) })
    Swag.require(negative.raised)
    Swag.require(negative.message() == "index -9223372036854775808 is outside the collection of length 1")

    let maximum = Swag.catchPanic(func||() { readUnsigned(Swag.U64.Max) })
    Swag.require(maximum.raised)
    Swag.require(maximum.message() == "index 18446744073709551615 is outside the collection of length 0")
}

// In-bound accesses (constant and dynamic) must not panic
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func arrayInBounds(idx: u64)->s32
    {
        var values: [3] s32
        values[0] = 1
        values[1] = 2
        values[2] = 3
        return values[0] + values[2] + values[idx]
    }

    const value = #run arrayInBounds(1)
    Swag.require(value == 6)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func sliceInBounds(idx: u64)->s32
    {
        var values: [3] s32
        values[0] = 7
        values[1] = 8
        values[2] = 9
        var slice: [..] s32 = values
        return slice[idx]
    }

    const value = #run sliceInBounds(2)
    Swag.require(value == 9)
}

// Variadic argument bound check
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func variadicBoundCheck(args: s32...)->s32
    {
        return args[3]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run variadicBoundCheck(10, 20, 30)
}

// Exact boundary: index == count is out of bounds
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func arrayExactBoundary(idx: u64)->s32
    {
        var values: [3] s32
        values[0] = 1
        values[1] = 2
        values[2] = 3
        return values[idx]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run arrayExactBoundary(3)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func sliceExactBoundary(idx: u64)->s32
    {
        var values: [2] s32
        values[0] = 5
        values[1] = 6
        var slice: [..] s32 = values
        return slice[idx]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run sliceExactBoundary(2)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func stringExactBoundary(idx: u64)->u8
    {
        var text: string = "abc"
        return text[idx]     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run stringExactBoundary(3)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func loopNegativeCount(count: s32)->s32
    {
        var result: s32 = 0
        for _ in count     // swc-expected-error {{safety_err_runtime}}
        {
            result += 1
        }
        return result
    }

    const value = #run loopNegativeCount(-1)
    Swag.require(value == 0)
}

// An inverted range selects nothing, so a loop over it runs zero times and the guard stays
// silent. Slicing keeps its check, because it asks for a length instead of a predicate.
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func loopInvertedSignedRange(low: s32, high: s32)->s32
    {
        var result: s32 = 0
        for i in low to high
        {
            result += i + 1
        }
        return result
    }

    const value = #run loopInvertedSignedRange(5, 4)
    #assert(value == 0)
    Swag.require(loopInvertedSignedRange(5, 4) == 0)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func loopInvertedUnsignedRange(low: u32, high: u32)->u32
    {
        var result: u32 = 0
        for i in low until high
        {
            result += i + 1
        }
        return result
    }

    const value = #run loopInvertedUnsignedRange(5, 4)
    #assert(value == 0)
    Swag.require(loopInvertedUnsignedRange(5, 4) == 0)
}

// The guard that did move to slicing: bounds out of order, and an upper bound past the source.
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func sliceInvertedRange(low: u64, high: u64)->u64
    {
        var storage: [4] s32        = [10, 20, 30, 40]
        let values:  [..] const s32 = storage
        return values[low to high].count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run sliceInvertedRange(3, 1)
    Swag.require(value == 0)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func sliceUpperOutOfSource(low: u64, high: u64)->u64
    {
        var storage: [4] s32        = [10, 20, 30, 40]
        let values:  [..] const s32 = storage
        return values[low to high].count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run sliceUpperOutOfSource(0, 10)
    Swag.require(value == 0)
}

#test
{
    #[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
    func sliceUntil(start, end: s64)
    {
        var values: [4] s32
        discard values[start until end]
    }

    #[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
    func sliceTo(start, end: u64)
    {
        var values: [4] s32
        discard values[start to end]
    }

    #[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
    func signedSliceTo(start, end: s64)
    {
        var values: [4] s32
        discard values[start to end]
    }

    var values: [4] s32
    Swag.require(values[0 until 0].count == 0)
    Swag.require(values[4 until 4].count == 0)
    Swag.require(values[0 to 3].count == 4)

    let inverted = Swag.catchPanic(func||() { sliceTo(3, 1) })
    Swag.require(inverted.raised)
    Swag.require(inverted.message() == "slice 3 to 1 (exclusive end 2) starts after its exclusive end (source length 4)")

    let pastEnd = Swag.catchPanic(func||() { sliceUntil(2, 5) })
    Swag.require(pastEnd.raised)
    Swag.require(pastEnd.message() == "slice 2 until 5 exceeds source length 4")

    let negativeStart = Swag.catchPanic(func||() { sliceUntil(Swag.S64.Min, 2) })
    Swag.require(negativeStart.raised)
    Swag.require(negativeStart.message() == "slice -9223372036854775808 until 2 has a negative start (source length 4)")

    let negativeEnd = Swag.catchPanic(func||() { sliceUntil(0, -1) })
    Swag.require(negativeEnd.raised)
    Swag.require(negativeEnd.message() == "slice 0 until -1 has a negative end (source length 4)")

    let wrappedEnd = Swag.catchPanic(func||() { sliceTo(0, Swag.U64.Max) })
    Swag.require(wrappedEnd.raised)
    Swag.require(wrappedEnd.message() == "slice 0 to 18446744073709551615 (exclusive end 0) wraps its exclusive end (source length 4)")

    let signedWrap = Swag.catchPanic(func||() { signedSliceTo(0, -1) })
    Swag.require(signedWrap.raised)
    Swag.require(signedWrap.message() == "slice 0 to -1 (exclusive end 0) has a negative end (source length 4)")
}

// An exclusive range with equal bounds is empty, so the guard must stay silent.
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func loopEmptyUnsignedRange(low: u32, high: u32)->u32
    {
        var result: u32 = 0
        for i in low until high
        {
            result += i + 1
        }
        return result
    }

    const value = #run loopEmptyUnsignedRange(4, 4)
    Swag.require(value == 0)
    Swag.require(loopEmptyUnsignedRange(4, 4) == 0)
    Swag.require(loopEmptyUnsignedRange(0, 0) == 0)
    Swag.require(loopEmptyUnsignedRange(0, 3) == 1 + 2 + 3)
}

#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func loopEmptySignedRange(low: s32, high: s32)->s32
    {
        var result: s32 = 0
        for i in low until high
        {
            result += i + 1
        }
        return result
    }

    const value = #run loopEmptySignedRange(-2, -2)
    Swag.require(value == 0)
    Swag.require(loopEmptySignedRange(-2, -2) == 0)
    Swag.require(loopEmptySignedRange(0, 0) == 0)
}

// When bound check is disabled, out-of-bounds access must not call the safety panic
#test
{
    #[Swag.Safety(.BoundCheck, false)]
    func arrayBoundCheckDisabled()->s32
    {
        var values: [2] s32
        values[0] = 1
        values[1] = 2
        var idx: u64 = 1
        return values[idx]
    }

    const value = #run arrayBoundCheckDisabled()
    Swag.require(value == 2)
}

#test
{
    #[Swag.Safety(.BoundCheck, false)]
    func loopNegativeCountDisabled(count: s32)->s32
    {
        var result: s32 = 0
        for _ in count
        {
            result += 1
        }
        return result
    }

    const value = #run loopNegativeCountDisabled(-1)
    Swag.require(value == 0)
}

// A range without an upper bound takes the rest, which is nothing at the end.
#test
{
    #[Swag.Safety(.BoundCheck, true)]
    func rest(text: string, first: u64)->string => text[first to]

    #[Swag.Safety(.BoundCheck, true)]
    func restOf(values: [..] const s32, first: u64)->u64
    {
        let result = values[first to]
        return result.count
    }

    const value = #run rest("", 0)
    Swag.require(value == "")
    Swag.require(rest("", 0) == "")
    Swag.require(rest("ab", 2) == "")
    Swag.require(rest("ab", 1) == "b")
    Swag.require(restOf([], 0) == 0)
    Swag.require(restOf([1, 2, 3], 3) == 0)
    Swag.require(restOf([1, 2, 3], 1) == 2)
}

struct SliceEndpointProbe {}

impl SliceEndpointProbe
{
    mtd const opSlice(first, end: u64)->string
    {
        discard first, end
        return ""
    }
}

#test
{
    // Even an unchecked collection must not receive the wrapped end.
    #[Swag.Safety(.BoundCheck, false), Swag.Safety(.Overflow, false)]
    func inclusiveEndWithNoSuccessor(last: u64)->string
    {
        let values = SliceEndpointProbe{}
        return values[to last]     // swc-expected-error {{safety_err_runtime}}
    }

    const result = #run inclusiveEndWithNoSuccessor(Swag.U64.Max)
    Swag.require(result == "")
}
