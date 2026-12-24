#global private

struct BorrowPair
{
    first, second: maybe *s32
}

struct BorrowBox { pair: BorrowPair }
struct BorrowBoxes { left, right: BorrowBox }

func copiedField()->maybe *s32
{
    var value    = 1
    let original = BorrowPair{first: ref value}
    let copied   = original
    return copied.first     // swc-expected-error {{sanity_err_borrow_escape}}
}

func assignedField()->maybe *s32
{
    var value    = 1
    let original = BorrowPair{first: ref value}
    var copied   = BorrowPair{}
    copied = original
    return copied.first     // swc-expected-error {{sanity_err_borrow_escape}}
}

func copiedNestedField()->maybe *s32
{
    var value    = 1
    let original = BorrowBox{pair: BorrowPair{first: ref value}}
    let copied   = original
    return copied.pair.first     // swc-expected-error {{sanity_err_borrow_escape}}
}

func copiedSubobject()->maybe *s32
{
    var value    = 1
    let original = BorrowBox{pair: BorrowPair{first: ref value}}
    let copied   = original.pair
    return copied.first     // swc-expected-error {{sanity_err_borrow_escape}}
}

func assignedSubobject()->maybe *s32
{
    var value    = 1
    let original = BorrowPair{first: ref value}
    var copied   = BorrowBox{}
    copied.pair = original
    return copied.pair.first     // swc-expected-error {{sanity_err_borrow_escape}}
}

func literalReadsPreviousField()->maybe *s32
{
    var value = 1
    var pair  = BorrowPair{first: ref value}
    pair = BorrowPair{second: pair.first}
    return pair.second     // swc-expected-error {{sanity_err_borrow_escape}}
}

func literalCopiesSubobject()->maybe *s32
{
    var value    = 1
    let original = BorrowPair{first: ref value}
    let copied   = BorrowBox{pair: original}
    return copied.pair.first     // swc-expected-error {{sanity_err_borrow_escape}}
}

func opaquePair(pointer: *s32)->BorrowPair => BorrowPair{first: pointer}

func copiedOpaqueSubobject(external: *s32)->BorrowPair
{
    var value    = 1
    var original = BorrowBox{}
    original.pair        = opaquePair(ref value)
    original.pair.second = external
    let copied = original.pair
    return copied     // swc-expected-error {{sanity_err_borrow_escape}}
}

func replacingOneSubobjectKeepsOther()->maybe *s32
{
    var value = 1
    var pair  = BorrowPair{second: ref value}
    pair.first = null
    return pair.second     // swc-expected-error {{sanity_err_borrow_escape}}
}

func replacingNestedSubobjectKeepsOther()->maybe *s32
{
    var value = 1
    var boxes = BorrowBoxes{}
    boxes.right.pair.first = ref value
    boxes.left = BorrowBox{}
    return boxes.right.pair.first     // swc-expected-error {{sanity_err_borrow_escape}}
}

func copiedArrayField()->maybe *s32
{
    var value = 1
    var original: [2] BorrowPair = [BorrowPair{}, BorrowPair{}]
    original[0].first = ref value
    let copied = original
    return copied[0].first     // swc-expected-error {{sanity_err_borrow_escape}}
}

func copiedDynamicElement(index: u64, external: *s32)->maybe *s32
{
    var value = 1
    var original: [2] BorrowPair = [BorrowPair{}, BorrowPair{}]
    original[0].first = ref value
    original[1].first = external
    let copied = original[index]
    return copied.first     // swc-expected-error {{sanity_err_borrow_escape}}
}

func copiedDynamicIndependentField(index: u64, external: *s32)->maybe *s32
{
    var value = 1
    var original: [2] BorrowPair = [BorrowPair{}, BorrowPair{}]
    original[0] = BorrowPair{first: ref value, second: external}
    original[1] = BorrowPair{second: external}
    let copied = original[index]
    return copied.second
}

func copiedIndependentField(external: *s32)->maybe *s32
{
    var value    = 1
    let original = BorrowPair{first: ref value, second: external}
    let copied   = original
    return copied.second
}

func reboundCopiedField(external: *s32)->BorrowPair
{
    var value    = 1
    let original = BorrowPair{first: ref value}
    var copied   = original
    copied.first = external
    return copied
}

func clearedCopiedSubobject()->BorrowBox
{
    var value    = 1
    let original = BorrowBox{pair: BorrowPair{first: ref value}}
    var copied   = original
    copied.pair = BorrowPair{}
    return copied
}

#test
{
    var value = 7
    Swag.require(deref unwrap copiedIndependentField(ref value) == 7)
    let rebound = reboundCopiedField(ref value)
    Swag.require(deref unwrap rebound.first == 7)
    Swag.require(clearedCopiedSubobject().pair.first == null)
    Swag.require(deref unwrap copiedDynamicIndependentField(0, ref value) == 7)
    Swag.require(deref unwrap copiedDynamicIndependentField(1, ref value) == 7)
}
