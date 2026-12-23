#global private
// The attributes of a struct describe that struct. A record declared by one of its fields is a type
// of its own, which can be copied when its fields can.
#[Swag.NoCopy]
struct NoCopyRing
{
    queue: [4] {lane: u32, rank: u64}
    head:  u32
}

#[Swag.NoCopy]
struct NoCopyGenericRing!{T, N: u64}
{
    item:  T
    queue: [N] {lane: u32, rank: u64}
    head:  u32
    pair:  struct{ first, second: T }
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
