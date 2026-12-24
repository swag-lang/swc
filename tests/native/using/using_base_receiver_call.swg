#global private

// A method of an embedded 'using' base called through the derived value: the receiver
// pointer must reach the base subobject through the using path. The castless UFCS route
// only holds when the receiver IS the pointee; skipping the cast here once dereferenced
// the receiver value as the pointer.
struct Box!{T}
{
    slot:  T
    count: u64
}

impl Box
{
    #[Swag.NoInline]
    mtd bump()
    {
        .count += 1
    }

    #[Swag.NoInline]
    mtd addValue(value: T)
    {
        .slot  = value
        .count += 1
    }

    #[Swag.NoInline]
    mtd addFwd(value: #fwd T)
    {
        .slot  = #fwd value
        .count += 1
    }
}

struct BoxPtr!{T}
{
    using base: Box!{maybe *T}
}

#test
{
    // Receiver only: no argument at all.
    var b: BoxPtr!{s32}
    b.bump()
    Swag.require(b.count == 1)
}

#test
{
    // By-value argument.
    var i = 7_s32
    var b: BoxPtr!{s32}
    b.addValue(ref i)
    Swag.require(b.count == 1)
    Swag.require(b.slot == ref i)
}

#test
{
    // '#fwd' argument, including a typed null constant.
    var i = 7_s32
    var b: BoxPtr!{s32}
    b.addFwd(ref i)
    Swag.require(b.count == 1)
    Swag.require(b.slot == ref i)
    b.addFwd(cast(maybe *s32, null))
    Swag.require(b.count == 2)
    Swag.require(b.slot == null)
}

#test
{
    // Control: the same calls on the base struct directly.
    var i = 7_s32
    var b: Box!{maybe *s32}
    b.bump()
    b.addValue(ref i)
    b.addFwd(ref i)
    Swag.require(b.count == 3)
    Swag.require(b.slot == ref i)
}
