#global #[Swag.StrictSafety]
#global public
using Core

// Types whose fields the tests of another source cannot write: a source that declares a type answers for its fields.

struct KeptHead
{
    readonly
    {
        count: u64
        items: [4] u8
    }

    other: u64
}

impl KeptHead
{
    mtd grow()
    {
        .count    += 1
        .items[0] = 1
    }
}

struct KeptHolder
{
    using head: KeptHead
    more:       u64
}

struct Gen!{T}
{
    readonly count: u64
    value: T
}
struct KeptSame
{
    count: u64
    items: [4] u8
    other: u64
}

struct KeptHidden
{
    private count: u64
    other:         u64
}

struct KeptBag
{
    #[Swag.View]
    data:  [*] u8
    count: u64
    name:  String
    flag:  bool
}

impl KeptBag
{
    mtd shrink()
    {
        .count = 0
    }
}

struct KeptBlock
{
    #[Swag.View]
    data:  [*] u8
    count: u64
}

struct KeptSpan
{
    count: u64
    size:  u64
}

// The numbers that go with the block are one level deeper.
struct KeptParts
{
    #[Swag.View]
    data:       [*] u8
    span:       KeptSpan
    sizes:      [2] u64
    ratio:      f64
    pair:       struct {first: u64, last: u64}
    using lent: KeptSpan
}

union KeptRaw
{
    #[Swag.View]
    data: [*] u8
    half: [2] u32
    real: f64
}

struct KeptOver
{
    using raw: KeptRaw
    count:     u64
    name:      string
}
