#global private
// The attributes of a struct describe that struct. A record declared by one of its fields is a type
// of its own, which can be copied when its fields can.
#[Swag.NoCopy]
struct NoCopyRing
{
    queue: [4] struct {lane: u32, rank: u64}
    head:  u32
}

#[Swag.NoCopy]
struct NoCopyGenericRing!{T, N: u64}
{
    item:  T
    queue: [N] struct {lane: u32, rank: u64}
    head:  u32
    pair:  struct{ first, second: T }
}

// The layout attributes of the struct stay its own next to an attribute its fields do not inherit.
#[Swag.NoCopy, Swag.Pack(1), Swag.Align(8)]
struct NoCopyPacked
{
    flag:  u8
    bytes: [6] u8
    last:  u8
}

#[Swag.Pack(1), Swag.NoCopy, Swag.Align(8)]
struct NoCopyPackedGeneric!{T}
{
    flag: u8
    item: T
    #[Swag.Align(4)]
    aligned: u8
}

impl NoCopyRing
{
    mtd pop()->u32
    {
        let oldest = .queue[.head]
        .head += 1
        return oldest.lane
    }
}

impl NoCopyGenericRing
{
    mtd pop()->u32
    {
        let oldest = .queue[.head]
        let pair   = .pair
        .head += 1
        return oldest.lane + cast(u32, pair.second)
    }
}

#test
{
    var ring: NoCopyRing
    ring.queue[1].lane = 5
    Swag.require(ring.pop() == 0)
    Swag.require(ring.pop() == 5)

    var generic: NoCopyGenericRing!{s32, 4}
    generic.queue[0].lane = 7
    generic.pair.second   = 2
    Swag.require(generic.pop() == 9)

    // The structs that carry the attribute still refuse the copy.
    let ringType:   typeinfo = #typeof(ring)
    let recordType: typeinfo = #typeof(ring.queue[0])
    Swag.require((ringType.flags & .CanCopy) == .Zero)
    Swag.require((recordType.flags & .CanCopy) == .CanCopy)
}

#test
{
    Swag.require(#sizeof(NoCopyPacked) == 8)
    Swag.require(#offsetof(NoCopyPacked.bytes) == 1)
    Swag.require(#offsetof(NoCopyPacked.last) == 7)
    Swag.require(#alignof(NoCopyPacked) == 8)

    Swag.require(#offsetof(NoCopyPackedGeneric!{u32}.item) == 1)
    Swag.require(#offsetof(NoCopyPackedGeneric!{u32}.aligned) == 8)
    Swag.require(#sizeof(NoCopyPackedGeneric!{u32}) == 16)
}
