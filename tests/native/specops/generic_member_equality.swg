#global private

struct EqualityCell!{T}
{
    source: maybe *const T
    value:  T
}

impl EqualityCell
{
    mtd const opEquals(other: EqualityCell)->bool => .value == other.value
}

struct EqualityPair!{T}
{
    cell:  EqualityCell!{T}
    label: s32
}

// The overload of a generic struct stands even when a member brings a comparison of its own.
impl EqualityPair
{
    mtd const opEquals(other: EqualityPair)->bool => .label == other.label
}

// Without an overload, the member decides.
struct EqualityHolder!{T}
{
    cell: EqualityCell!{T}
}

#test
{
    var x, y: s32
    let a = EqualityPair!{s32}{{ref x, 1}, 5}
    let b = EqualityPair!{s32}{{ref y, 2}, 5}
    let c = EqualityPair!{s32}{{ref x, 1}, 6}
    Swag.require(a == b and a != c)

    let d = EqualityHolder!{s32}{{ref x, 1}}
    let e = EqualityHolder!{s32}{{ref y, 1}}
    let f = EqualityHolder!{s32}{{ref x, 2}}
    Swag.require(d == e and d != f)
}
