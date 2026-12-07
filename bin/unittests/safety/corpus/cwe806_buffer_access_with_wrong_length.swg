#global private

using Swag
using Corpus

// -----------------------------------------------------------------------------
// CWE-806 - Buffer access using size of source buffer
//
// The access is bounded, but by the wrong buffer's size. The check is there and it answers
// the wrong question.
//
// Swag: a slice pairs storage with a count, and every access is checked against THAT count.
// So the class survives in exactly one form - when the pair itself is a lie. Building the
// pair is 'Swag.makeSlice' or 'Swag.makeString', which takes the count on trust; from that point
// on the bound check faithfully enforces the wrong bound.
// -----------------------------------------------------------------------------

// --- Faults ---

// The count comes from the source buffer, and the view addresses the destination.
func viewWithSourceCount(index: u64)->u8
{
    var source:      [16] u8
    var destination: [4] u8
    let view = Swag.makeSlice(ref destination[0], source.count)     // swc-expected-error {{safety_err_runtime}}
    return view[index]
}

func viewWithSourceCountThroughPointerAlias(index: u64)->u8
{
    var source:      [16] u8
    var destination: [4] u8
    let firstPointer = ref destination[0]
    let pointer      = firstPointer
    let view         = Swag.makeSlice(pointer, source.count)     // swc-expected-error {{safety_err_runtime}}
    return view[index]
}

func viewWithSourceCountThroughDynamicPointerAlias(index: u64)->u64
{
    var source:      [16] u8
    var destination: [4] u8
    let stableIndex  = index
    let firstPointer = ref destination[stableIndex]
    let pointer      = firstPointer
    let view         = Swag.makeSlice(pointer, source.count)     // swc-expected-error {{safety_err_runtime}}
    return view.count
}

#[Swag.Safety(.BoundCheck, false)]
func emptyViewAtEndThroughDynamicPointerAlias(index: u64)->u64
{
    var destination: [4] u8
    let stableIndex  = index
    let firstPointer = ref destination[stableIndex]
    let pointer      = firstPointer
    return Swag.makeSlice(pointer, 0).count     // swc-expected-error {{safety_err_runtime}}
}

// Once the pair is honest, the same access IS judged: the fault is the count, not the index.
#[Swag.Safety(.BoundCheck, true)]
func viewWithOwnCount(index: u64)->u8
{
    var destination: [4] u8
    let view = Swag.makeSlice(ref destination[0], destination.count)
    return view[index]     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    #run viewWithSourceCount(opaqueU64(8))
}

#test
{
    #run viewWithSourceCountThroughPointerAlias(opaqueU64(8))
}

#test
{
    #run viewWithSourceCountThroughDynamicPointerAlias(opaqueU64(0))
}

#test
{
    #run emptyViewAtEndThroughDynamicPointerAlias(opaqueU64(4))
}

#test
{
    #run viewWithOwnCount(opaqueU64(8))
}

// --- Sound ---

// A sized value converts to a slice without anyone naming a count, which is why the
// idiomatic spelling cannot carry this fault at all.
func viewFromSizedValue()->s64
{
    var storage: [4] u8
    let view:    [..] u8 = storage
    return view.count
}

func viewFromInteriorElement(index: u64)->u8
{
    var destination: [4] u8
    let view = Swag.makeSlice(ref destination[1], 3)
    return view[index]
}

func viewFromOnePastEnd()->u64
{
    var destination: [4] u8
    let view = Swag.makeSlice(ref destination[4], 1)     // swc-expected-error {{safety_err_runtime}}
    return view.count
}

func viewFromDynamicElement(index: u64)->u64
{
    var destination: [4] u8
    let view = Swag.makeSlice(ref destination[index], 1)     // swc-expected-error {{safety_err_runtime}}
    return view.count
}

func viewFromNegativeElement(index: s64)->u64
{
    var destination: [4] u8
    let view = Swag.makeSlice(ref destination[index], 1)     // swc-expected-error {{safety_err_runtime}}
    return view.count
}

func emptyViewFromOnePast()->u64
{
    var destination: [4] u8
    let view = Swag.makeSlice(ref destination[4], 0)     // swc-expected-error {{safety_err_runtime}}
    return view.count
}

func stringWithSourceCount()->u64
{
    var source:      [16] u8
    var destination: [4] u8
    return Swag.makeString(ref destination[0], source.count).count     // swc-expected-error {{safety_err_runtime}}
}

func stringWithSourceCountThroughPointerAlias()->u64
{
    var source:      [16] u8
    var destination: [4] u8
    let firstPointer = ref destination[0]
    let pointer      = firstPointer
    return Swag.makeString(pointer, source.count).count     // swc-expected-error {{safety_err_runtime}}
}

func stringWithSourceCountThroughDynamicPointerAlias(index: u64)->u64
{
    var source:      [16] u8
    var destination: [4] u8
    let stableIndex  = index
    let firstPointer = ref destination[stableIndex]
    let pointer      = firstPointer
    return Swag.makeString(pointer, source.count).count     // swc-expected-error {{safety_err_runtime}}
}

func viewFromInteriorThroughDynamicPointerAlias(index: u64)->u64
{
    var destination: [4] u8
    let stableIndex  = index
    let firstPointer = ref destination[stableIndex]
    let pointer      = firstPointer
    return Swag.makeSlice(pointer, 3).count
}

func stringFromInteriorThroughDynamicPointerAlias(index: u64)->u64
{
    var destination: [4] u8
    let stableIndex  = index
    let firstPointer = ref destination[stableIndex]
    let pointer      = firstPointer
    return Swag.makeString(pointer, 3).count
}

func stringFromDynamicElement(index: u64)->u64
{
    var destination: [4] u8
    return Swag.makeString(ref destination[index], 2).count     // swc-expected-error {{safety_err_runtime}}
}

func stringFromInteriorElement(index: u64)->u64
{
    var destination: [4] u8
    return Swag.makeString(ref destination[index], 4 - index).count
}

#test
{
    Swag.require(viewFromSizedValue() == 4)
    Swag.require(viewFromInteriorElement(opaqueU64(2)) == 0)
    var destination: [4] u8
    let firstPointer = ref destination[0]
    let pointer      = firstPointer
    Swag.require(Swag.makeSlice(pointer, destination.count).count == 4)
    Swag.require(Swag.makeString(pointer, destination.count).count == 4)
    Swag.require(viewFromInteriorThroughDynamicPointerAlias(opaqueU64(1)) == 3)
    Swag.require(stringFromInteriorThroughDynamicPointerAlias(opaqueU64(1)) == 3)
}

#test
{
    #run viewFromOnePastEnd()
}

#test
{
    #run viewFromDynamicElement(opaqueU64(4))
}

#test
{
    Swag.require(viewFromDynamicElement(opaqueU64(1)) == 1)
}

#test
{
    #run viewFromNegativeElement(opaqueS64(-1))
}

#test
{
    Swag.require(emptyViewFromOnePast() == 0)
}

#test
{
    #run stringWithSourceCount()
}

#test
{
    #run stringWithSourceCountThroughPointerAlias()
}

#test
{
    #run stringWithSourceCountThroughDynamicPointerAlias(opaqueU64(0))
}

#test
{
    #run stringFromDynamicElement(opaqueU64(3))
}

#test
{
    Swag.require(stringFromInteriorElement(opaqueU64(1)) == 3)
}
