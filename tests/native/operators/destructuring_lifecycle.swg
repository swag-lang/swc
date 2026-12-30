#global private

// A destructured field that lands in storage of its own was copied bit for bit, so its lifecycle
// hook must run exactly as for a single declaration: 'opPostMove' when the source is a temporary,
// whatever error-management keyword wraps it and whether or not the temporary has a drop, and
// 'opPostCopy' when the source is a named value that keeps its field.

var DestructuringDrops:   s32
var DestructuringDropSum: s32
var DestructuringCopies:  s32

// Points at its own storage: only the post-move and post-copy hooks keep the pointer right.
struct DestructuringSelfRef
{
    ptr:     maybe *s32
    storage: s32
}

impl DestructuringSelfRef
{
    mtd opPostMove() { .ptr = ref .storage }
    mtd opPostCopy() { .ptr = ref .storage }
    mtd const isValid()->bool => .ptr == ref .storage
}

// The same shape with a drop, so the temporary owning it carries a drop of its own.
struct DestructuringOwner
{
    ptr:     maybe *s32
    storage: s32
}

impl DestructuringOwner
{
    mtd opPostMove() { .ptr = ref .storage }
    mtd opPostCopy()
    {
        if .ptr
        {
            .storage = deref .ptr
        }
        .ptr = ref .storage
        DestructuringCopies += 1
    }
    mtd opDrop()
    {
        if .storage != 0
        {
            DestructuringDrops   += 1
            DestructuringDropSum += .storage
            .storage = 0
        }
    }

    mtd const isValid()->bool => .ptr == ref .storage
}

func makeDestructuringValue!{T}(value: s32)->T
{
    var result: #returntype
    result.storage = value
    result.ptr     = ref result.storage
    return result
}

func makeDestructuringPair!{T}()->struct { first: T, count: u32 }
{
    var result: #returntype
    result.first = makeDestructuringValue!{T}(5)
    result.count = 9
    return result
}

func makeDestructuringPairFail!{T}()->struct { first: T, count: u32 } fail
{
    var result: #returntype
    result.first = makeDestructuringValue!{T}(6)
    result.count = 9
    return result
}

#test
{
    let {first, count} = makeDestructuringPair!{DestructuringSelfRef}()
    Swag.require(first.isValid() and count == 9)

    let {first: caught} = catch makeDestructuringPairFail!{DestructuringSelfRef}() orelse {first: DestructuringSelfRef{}, count: 0_u32}
    Swag.require(caught.isValid())

    let {first: expected} = expect makeDestructuringPairFail!{DestructuringSelfRef}()
    Swag.require(expected.isValid())
}

#test
{
    DestructuringDrops = 0
    scope
    {
        let {first: owned} = makeDestructuringPair!{DestructuringOwner}()
        Swag.require(owned.isValid())
        let {first: caught} = catch makeDestructuringPairFail!{DestructuringOwner}() orelse {first: DestructuringOwner{}, count: 0_u32}
        Swag.require(caught.isValid())
    }

    Swag.require(DestructuringDrops == 2)
}

#test
{
    DestructuringDrops = 0
    scope
    {
        let pair = makeDestructuringPair!{DestructuringOwner}()
        let {first, count} = pair
        Swag.require(first.isValid() and pair.first.isValid())
        Swag.require(count == 9)
    }

    // The named source keeps its field, so both copies are dropped.
    Swag.require(DestructuringDrops == 2)
}

func makeDestructuringOwners()->struct {kept: DestructuringOwner, skipped: DestructuringOwner}
{
    var result: #returntype
    result.kept    = makeDestructuringValue!{DestructuringOwner}(7)
    result.skipped = makeDestructuringValue!{DestructuringOwner}(8)
    return result
}

#test
{
    DestructuringDrops = 0
    scope
    {
        let {kept: value} = makeDestructuringOwners()
        Swag.require(value.isValid())
        Swag.require(DestructuringDrops == 1)
    }
    Swag.require(DestructuringDrops == 2)
}

#test
{
    DestructuringDrops = 0
    let {kept: _, skipped: _} = makeDestructuringOwners()
    Swag.require(DestructuringDrops == 2)
}

func makeReorderedDestructuringOwners()->struct {skipped: DestructuringOwner, kept: DestructuringOwner}
{
    var result: #returntype
    result.skipped = makeDestructuringValue!{DestructuringOwner}(70)
    result.kept    = makeDestructuringValue!{DestructuringOwner}(80)
    return result
}

#test
{
    DestructuringDrops = 0
    scope
    {
        let value: struct {kept: DestructuringOwner, skipped: DestructuringOwner} = makeReorderedDestructuringOwners()
        Swag.require(value.kept.isValid() and value.skipped.isValid())
    }
    Swag.require(DestructuringDrops == 2)
}

#test
{
    DestructuringDrops   = 0
    DestructuringDropSum = 0
    scope
    {
        var value = {kept: makeDestructuringValue!{DestructuringOwner}(1), skipped: makeDestructuringValue!{DestructuringOwner}(2)}
        value = makeReorderedDestructuringOwners()
        Swag.require(value.kept.isValid() and value.skipped.isValid())
        Swag.require(DestructuringDropSum == 3)
    }
    Swag.require(DestructuringDrops == 4 and DestructuringDropSum == 153)
}

#test
{
    DestructuringDrops  = 0
    DestructuringCopies = 0
    scope
    {
        let source = makeReorderedDestructuringOwners()
        let value: struct {kept: DestructuringOwner, skipped: DestructuringOwner} = source
        Swag.require(value.kept.isValid() and value.skipped.isValid())
        Swag.require(source.kept.isValid() and source.skipped.isValid())
        Swag.require(DestructuringCopies == 2)
    }
    Swag.require(DestructuringDrops == 4)
}

impl DestructuringOwner
{
    mtd const opEquals(other: DestructuringOwner)->bool => .storage == other.storage
}

#test
{
    DestructuringDrops  = 0
    DestructuringCopies = 0
    scope
    {
        let left  = {first: makeDestructuringValue!{DestructuringOwner}(1), second: makeDestructuringValue!{DestructuringOwner}(2)}
        let right = {second: makeDestructuringValue!{DestructuringOwner}(2), first: makeDestructuringValue!{DestructuringOwner}(1)}
        Swag.require(left == right)
        Swag.require(DestructuringCopies == 0 and DestructuringDrops == 0)
    }
    Swag.require(DestructuringDrops == 4)
}

#[Swag.NoCopy]
struct TupleRecordHandle { value: s32 }

impl TupleRecordHandle
{
    mtd opDrop() {}
    mtd const opEquals(other: TupleRecordHandle)->bool => .value == other.value
}

#test
{
    let left  = {handle: TupleRecordHandle{7}, count: 2}
    let right = {count: 2, handle: TupleRecordHandle{7}}
    Swag.require(left == right)
}

#test
{
    let source  = {handle: TupleRecordHandle{7}, count: 2}
    let {count} = source
    Swag.require(count == 2 and source.handle.value == 7)
}

#test
{
    DestructuringDrops   = 0
    DestructuringDropSum = 0
    DestructuringCopies  = 0
    scope
    {
        var source = makeReorderedDestructuringOwners()
        let {kept} = #move source
        Swag.require(kept.isValid() and kept.storage == 80)
        Swag.require(DestructuringCopies == 0)
        Swag.require(source.kept.storage == 0 and source.skipped.storage == 0)
    }
    Swag.require(DestructuringDrops == 2 and DestructuringDropSum == 150)
}

#test
{
    DestructuringDrops   = 0
    DestructuringDropSum = 0
    DestructuringCopies  = 0
    scope
    {
        var owners = makeReorderedDestructuringOwners()
        destructure {kept: owners.skipped, skipped: owners.kept} = owners
        Swag.require(owners.kept.storage == 70 and owners.skipped.storage == 80)
        Swag.require(owners.kept.isValid() and owners.skipped.isValid())
        Swag.require(DestructuringCopies == 2 and DestructuringDrops == 2)
    }
    Swag.require(DestructuringDrops == 4 and DestructuringDropSum == 300)
}
