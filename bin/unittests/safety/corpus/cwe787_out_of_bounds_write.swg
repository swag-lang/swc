#global private

using Swag
using Corpus

// -----------------------------------------------------------------------------
// CWE-787 - Out-of-bounds write
//
// The write sink. Kept apart from CWE-125 because a read folds into an addressing mode and a
// write does not, so the two reach the guard through different lowering.
//
// Swag: slices and direct fixed-array memory-intrinsic operands with constant or dynamic element
// offsets carry a checked extent. Raw pointers do not, so operations on derived pointers remain a
// trust boundary.
// -----------------------------------------------------------------------------

// --- Faults ---

#[Swag.Safety(.BoundCheck, true)]
func writeSlice(index: u64)
{
    var storage        = [0, 0, 0]
    var view: [..] s32 = storage
    view[index] = 1     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run writeSlice(opaqueU64(3))
}

// A loop whose bound is computed one element too far.
#[Swag.Safety(.BoundCheck, true)]
func fillPastEnd(count: u64)
{
    var storage: [4] s32
    for index in count
    {
        storage[index] = 1     // swc-expected-error {{safety_err_runtime}}
    }
}

#test
{
    #run fillPastEnd(opaqueU64(5))
}

#[Swag.Safety(.BoundCheck, true)]
func fillRangePastEnd()
{
    var storage: [4] s32
    for index in 0 to 4
    {
        storage[index] = 1     // swc-expected-error {{safety_err_runtime}}
    }
}

#test
{
    #run fillRangePastEnd()
}

#[Swag.Safety(.BoundCheck, true)]
func fillRangeBeforeStart()
{
    var storage: [4] s32
    for index in -1 until 3
    {
        storage[index] = 1     // swc-expected-error {{safety_err_runtime}}
    }
}

#test
{
    #run fillRangeBeforeStart()
}

#[Swag.Safety(.BoundCheck, true)]
func fillRangeWithChangedIndex()
{
    var storage: [4] s32
    for index in 0 until 4
    {
        index = 4
        storage[index] = 1     // swc-expected-error {{safety_err_runtime}}
    }
}

#test
{
    #run fillRangeWithChangedIndex()
}

func memcpyPastEnd()
{
    var source:      [16] u8
    var destination: [4] u8
    Swag.memcpy(ref destination[0], ref source[0], source.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memcpyPastEnd()
}

func memcpySourcePastEnd()
{
    var source:      [4] u8
    var destination: [16] u8
    Swag.memcpy(ref destination[0], ref source[0], destination.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memcpySourcePastEnd()
}

func memmovePastEnd()
{
    var source:      [16] u8
    var destination: [4] u8
    Swag.memmove(ref destination[0], ref source[0], source.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memmovePastEnd()
}

func memmoveSourcePastEnd()
{
    var source:      [4] u8
    var destination: [16] u8
    Swag.memmove(ref destination[0], ref source[0], destination.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memmoveSourcePastEnd()
}

func memsetPastEnd()
{
    var destination: [4] u8
    Swag.memset(ref destination[0], 0, 5)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memsetPastEnd()
}

func memcpyDynamicPastEnd(index: u64)
{
    var source:      [4] u8
    var destination: [4] u8
    Swag.memcpy(ref destination[index], ref source[0], 2)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memcpyDynamicPastEnd(opaqueU64(3))
}

func memmoveDynamicPastEnd(index: u64)
{
    var storage: [4] u8
    Swag.memmove(ref storage[index], ref storage[0], 2)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memmoveDynamicPastEnd(opaqueU64(3))
}

func memcpyDynamicSourcePastEnd(index: u64)
{
    var source:      [4] u8
    var destination: [4] u8
    Swag.memcpy(ref destination[0], ref source[index], 2)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memcpyDynamicSourcePastEnd(opaqueU64(3))
}

func memmoveDynamicSourcePastEnd(index: u64)
{
    var source:      [4] u8
    var destination: [4] u8
    Swag.memmove(ref destination[0], ref source[index], 2)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memmoveDynamicSourcePastEnd(opaqueU64(3))
}

func memsetDynamicPastEnd(index: u64)
{
    var destination: [4] u8
    Swag.memset(ref destination[index], 0, 2)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memsetDynamicPastEnd(opaqueU64(3))
}

func memsetDynamicNegative(index: s64)
{
    var destination: [4] u8
    Swag.memset(ref destination[index], 0, 1)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memsetDynamicNegative(opaqueS64(-1))
}

func memsetEmptyOnePast()
{
    var destination: [4] u8
    Swag.memset(ref destination[4], 0, 0)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run memsetEmptyOnePast()
}

func copyFromDynamicInterior(index: u64)->u8
{
    var source:      [4] u8
    var destination: [4] u8
    Swag.memcpy(ref destination[index], ref source[index], 4 - index)
    return destination[3]
}

func moveFromDynamicInterior(index: u64)->u8
{
    var storage: [4] u8
    Swag.memmove(ref storage[index], ref storage[index], 4 - index)
    return storage[3]
}

func fillDynamicInterior(index: u64)->u8
{
    var destination: [4] u8
    Swag.memset(ref destination[index], 0, 4 - index)
    return destination[3]
}

func fillDynamicWideInterior(index: u64)->u16
{
    var destination: [4] u16
    Swag.memset(ref destination[index], 0, (4 - index) * 2)
    return destination[3]
}

#test
{
    Swag.require(copyFromDynamicInterior(opaqueU64(2)) == 0)
    Swag.require(moveFromDynamicInterior(opaqueU64(2)) == 0)
    Swag.require(fillDynamicInterior(opaqueU64(2)) == 0)
    Swag.require(fillDynamicWideInterior(opaqueU64(2)) == 0)
}

func copyArrayExactly()->u8
{
    var source:      [4] u8
    var destination: [4] u8
    Swag.memcpy(ref destination[0], ref source[0], source.count)
    return destination[3]
}

#test
{
    Swag.require(copyArrayExactly() == 0)
}

func copyPastEndThroughLocalPointer()
{
    var source:      [5] u8
    var destination: [4] u8
    let destinationPointer = ref destination[0]
    Swag.memcpy(destinationPointer, ref source[0], source.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run copyPastEndThroughLocalPointer()
}

func copyPastEndThroughLocalPointerChain()
{
    var source:      [5] u8
    var destination: [4] u8
    let firstPointer       = ref destination[0]
    let destinationPointer = firstPointer
    Swag.memcpy(destinationPointer, ref source[0], source.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run copyPastEndThroughLocalPointerChain()
}

func copyPastEndThroughDynamicLocalPointer(index: u64)
{
    var source:      [5] u8
    var destination: [4] u8
    let stableIndex  = index
    let firstPointer = ref destination[stableIndex]
    let pointer      = firstPointer
    Swag.memcpy(pointer, ref source[0], source.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run copyPastEndThroughDynamicLocalPointer(opaqueU64(0))
}

func movePastEndThroughDynamicLocalPointer(index: u64)
{
    var source:      [5] u8
    var destination: [4] u8
    let stableIndex  = index
    let firstPointer = ref destination[stableIndex]
    let pointer      = firstPointer
    Swag.memmove(pointer, ref source[0], source.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run movePastEndThroughDynamicLocalPointer(opaqueU64(0))
}

func fillPastEndThroughDynamicLocalPointer(index: u64)
{
    var destination: [4] u8
    let stableIndex  = index
    let firstPointer = ref destination[stableIndex]
    let pointer      = firstPointer
    Swag.memset(pointer, 0, 5)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run fillPastEndThroughDynamicLocalPointer(opaqueU64(0))
}

func copySourcePastEndThroughDynamicLocalPointer(index: u64)
{
    var source:      [4] u8
    var destination: [5] u8
    let stableIndex  = index
    let firstPointer = ref source[stableIndex]
    let pointer      = firstPointer
    Swag.memcpy(ref destination[0], pointer, destination.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run copySourcePastEndThroughDynamicLocalPointer(opaqueU64(0))
}

func moveSourcePastEndThroughDynamicLocalPointer(index: u64)
{
    var source:      [4] u8
    var destination: [5] u8
    let stableIndex  = index
    let firstPointer = ref source[stableIndex]
    let pointer      = firstPointer
    Swag.memmove(ref destination[0], pointer, destination.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run moveSourcePastEndThroughDynamicLocalPointer(opaqueU64(0))
}

func copyPastEndThroughEightDynamicPointerAliases(index: u64)
{
    var source:      [5] u8
    var destination: [4] u8
    let stableIndex = index
    let pointer1    = ref destination[stableIndex]
    let pointer2    = pointer1
    let pointer3    = pointer2
    let pointer4    = pointer3
    let pointer5    = pointer4
    let pointer6    = pointer5
    let pointer7    = pointer6
    let pointer8    = pointer7
    Swag.memcpy(pointer8, ref source[0], source.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run copyPastEndThroughEightDynamicPointerAliases(opaqueU64(0))
}

func copySourcePastEndThroughLocalPointerChain()
{
    var source:      [4] u8
    var destination: [5] u8
    let firstPointer  = ref source[0]
    let sourcePointer = firstPointer
    Swag.memcpy(ref destination[0], sourcePointer, destination.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run copySourcePastEndThroughLocalPointerChain()
}

func movePastEndThroughLocalPointerChain()
{
    var source:      [5] u8
    var destination: [4] u8
    let firstPointer       = ref destination[0]
    let destinationPointer = firstPointer
    Swag.memmove(destinationPointer, ref source[0], source.count)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run movePastEndThroughLocalPointerChain()
}

func fillPastEndThroughLocalPointerChain()
{
    var destination: [4] u8
    let firstPointer       = ref destination[0]
    let destinationPointer = firstPointer
    Swag.memset(destinationPointer, 0, 5)     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run fillPastEndThroughLocalPointerChain()
}

// --- Sound ---

func copyArrayExactlyThroughLocalPointer()->u8
{
    var source:      [4] u8
    var destination: [4] u8
    let destinationPointer = ref destination[0]
    Swag.memcpy(destinationPointer, ref source[0], source.count)
    return destination[3]
}

func copyArrayExactlyThroughLocalPointerChain()->u8
{
    var source:      [4] u8
    var destination: [4] u8
    let firstPointer       = ref destination[0]
    let destinationPointer = firstPointer
    Swag.memcpy(destinationPointer, ref source[0], source.count)
    return destination[3]
}

func copyMoveAndFillExactlyThroughLocalPointerChain()->u8
{
    var source:      [4] u8
    var destination: [4] u8
    let sourcePointer      = ref source[0]
    let sourceStart        = sourcePointer
    let destinationPointer = ref destination[0]
    let destinationStart   = destinationPointer
    Swag.memcpy(destinationStart, sourceStart, source.count)
    Swag.memmove(destinationStart, sourceStart, source.count)
    Swag.memset(destinationStart, 0, destination.count)
    return destination[3]
}

func copyExactlyThroughDynamicLocalPointer(index: u64)->u8
{
    var source:      [4] u8
    var destination: [4] u8
    let stableIndex  = index
    let firstPointer = ref destination[stableIndex]
    let pointer      = firstPointer
    Swag.memcpy(pointer, ref source[0], source.count - stableIndex)
    return destination[3]
}

func moveAndFillExactlyThroughDynamicLocalPointer(index: u64)->u8
{
    var source:      [4] u8
    var destination: [4] u8
    let stableIndex      = index
    let sourceStart      = ref source[stableIndex]
    let destinationStart = ref destination[stableIndex]
    Swag.memmove(destinationStart, sourceStart, source.count - stableIndex)
    Swag.memset(destinationStart, 0, destination.count - stableIndex)
    return destination[3]
}

func copyExactlyThroughEightDynamicPointerAliases(index: u64)->u8
{
    var source:      [4] u8
    var destination: [4] u8
    let stableIndex = index
    let pointer1    = ref destination[stableIndex]
    let pointer2    = pointer1
    let pointer3    = pointer2
    let pointer4    = pointer3
    let pointer5    = pointer4
    let pointer6    = pointer5
    let pointer7    = pointer6
    let pointer8    = pointer7
    Swag.memcpy(pointer8, ref source[0], source.count - stableIndex)
    return destination[3]
}

func fillExactly()->s32
{
    var storage: [4] s32
    for index in storage.count
    {
        storage[index] = cast(s32, index)
    }
    return storage[3]
}

func fillRangeExactly()->s32
{
    var storage: [4] s32
    for index in 0 until 4
    {
        storage[index] = index
    }
    return storage[3]
}

func fillRangeInclusive()->s32
{
    var storage: [4] s32
    for index in 1 to 3
    {
        storage[index] = index
    }
    return storage[3]
}

func fillRangeWithSafeChangedIndex()->s32
{
    var storage: [4] s32
    for index in 0 until 4
    {
        if index == 0
        {
            index = 2
        }
        storage[index] = index
    }
    return storage[2] + storage[3]
}

func sumRangeWithChangedNegativeIndex()->s32
{
    var sum     = 0
    var changed = false
    for index in -1 to 1
    {
        if index == 0 and not changed
        {
            index   = -2
            changed = true
        }
        sum += index
    }
    return sum
}

func firstWideRangeIndex()->s64
{
    for index in -1 to 2147483648
    {
        return index
    }
    return 0
}

func sumWideRangeIndices()->s64
{
    var sum: s64
    for index in 2147483647 until 2147483649
    {
        sum += index
    }
    return sum
}

#test
{
    Swag.require(copyArrayExactlyThroughLocalPointer() == 0)
    Swag.require(copyArrayExactlyThroughLocalPointerChain() == 0)
    Swag.require(copyMoveAndFillExactlyThroughLocalPointerChain() == 0)
    Swag.require(copyExactlyThroughDynamicLocalPointer(opaqueU64(2)) == 0)
    Swag.require(moveAndFillExactlyThroughDynamicLocalPointer(opaqueU64(1)) == 0)
    Swag.require(copyExactlyThroughEightDynamicPointerAliases(opaqueU64(2)) == 0)
    Swag.require(fillExactly() == 3)
    Swag.require(fillRangeExactly() == 3)
    Swag.require(fillRangeInclusive() == 3)
    Swag.require(fillRangeWithSafeChangedIndex() == 5)
    Swag.require(sumRangeWithChangedNegativeIndex() == -3)
    Swag.require(firstWideRangeIndex() == -1)
    Swag.require(sumWideRangeIndices() == 4294967295)
}
