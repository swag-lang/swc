#global private

struct EqualityPoint
{
    x, y: s32
}

// Equality reads both operands, so the same const qualification accepted by an
// assignment must also be accepted by the comparison in either direction.
#test
{
    var mutableBytes: [4] u8        = [1, 2, 3, 4]
    let mutableView:  [..] u8       = mutableBytes
    let readOnlyView: [..] const u8 = mutableBytes

    Swag.require(mutableView == readOnlyView)
    Swag.require(readOnlyView == mutableView)
    Swag.require(mutableView == [1_u8, 2_u8, 3_u8, 4_u8])
    Swag.require([1_u8, 2_u8, 3_u8, 4_u8] == readOnlyView)

    let missing: maybe [..] const u8 = null
    Swag.require(missing != mutableView)
    Swag.require(mutableView != missing)
}

// Fixed arrays follow the same read-only qualification rule.
#test
{
    var mutableArray:  [4] u8       = [1, 2, 3, 4]
    let readOnlyArray: [4] const u8 = mutableArray
    Swag.require(mutableArray == readOnlyArray)
    Swag.require(readOnlyArray == mutableArray)
}

// Reference normalization must happen before a structure literal is contextualized.
#test
{
    var point = EqualityPoint{10, 20}
    let pointRef: *const EqualityPoint = ref point
    Swag.require(deref pointRef == EqualityPoint{10, 20})
    Swag.require(EqualityPoint{10, 20} == deref pointRef)
}
