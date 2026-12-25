#global private

// A record literal gives each untyped number its default type before it stores its fields: an
// untyped number has no size, so the fields after it would share its place.

struct Handle
{
    id: u32
}

impl Handle
{
    mtd opDrop() {}
}

#[Swag.NoInline]
func openHandle(id: u32)->Handle => {id}

#[Swag.NoInline]
func makeRecord()->struct { owner: Handle; rank: s32; scale: f32 }
{
    return {scale: 2.5, owner: openHandle(7), rank: 3}
}

// Numbers before, between and after typed fields.
#test
{
    let record = {scale: 1.5, owner: openHandle(7), rank: 5, code: 9_u8}
    #assert(#typeof(record.scale) == f64)
    #assert(#typeof(record.rank) == s32)
    Swag.require(record.scale == 1.5 and record.owner.id == 7 and record.rank == 5 and record.code == 9)

    let wrapped = ({owner: openHandle(7), rank: 1, tail: openHandle(9)})
    Swag.require(wrapped.owner.id == 7 and wrapped.rank == 1 and wrapped.tail.id == 9)
}

// Nested records and tuples.
#test
{
    let record = {rank: 1, inner: {level: 2, deep: {step: 3, owner: openHandle(4)}}, pair: (5, openHandle(6)), last: 7}
    Swag.require(record.rank == 1 and record.inner.level == 2)
    Swag.require(record.inner.deep.step == 3 and record.inner.deep.owner.id == 4)
    Swag.require(record.pair.item0 == 5 and record.pair.item1.id == 6 and record.last == 7)
}

// An assignment and a declared type give the fields by name, in any order.
#test
{
    var record = {rank: 1, owner: openHandle(2), last: 3}
    record = {rank: 4, owner: openHandle(5), last: 6}
    Swag.require(record.rank == 4 and record.owner.id == 5 and record.last == 6)

    record = {last: 7, rank: 8, owner: openHandle(9)}
    Swag.require(record.rank == 8 and record.owner.id == 9 and record.last == 7)

    let declared: struct { owner: Handle; last: s32; rank: s32 } = {rank: 1, owner: openHandle(2), last: 3}
    Swag.require(declared.owner.id == 2 and declared.last == 3 and declared.rank == 1)

    let returned = makeRecord()
    Swag.require(returned.owner.id == 7 and returned.rank == 3 and returned.scale == 2.5)
}

// A field read directly from the literal.
#test
{
    Swag.require({owner: openHandle(7), rank: 4, tail: openHandle(9)}.rank == 4)
    Swag.require({owner: openHandle(7), rank: 4, tail: openHandle(9)}.tail.id == 9)
}

func recordSize!{T}(_: T)->u64       => #sizeof(T)
func recordScale!{T}(record: T)->f64 => cast(f64, record.scale)

// A type argument deduced from a literal with a runtime field gives every untyped number its place.
#test
{
    let rank = openHandle(3).id
    Swag.require(recordSize({rank: rank, scale: 0.25}) == 16)
    Swag.require(recordScale({rank: rank, scale: 0.25}) == 0.25)
    Swag.require(recordScale({scale: 0.25, rank: rank}) == 0.25)
    Swag.require(recordScale({level: 0.5, scale: 0.25, inner: {step: 1, rank: rank}}) == 0.25)
}
