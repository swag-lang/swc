#global private

var CatchDiscardTarget: s32 = 42
var CatchDiscardDrops:  s32

struct CatchDiscardOwner
{
    target: *s32
    marker: s32 = 23
}

impl CatchDiscardOwner
{
    mtd opDrop()
    {
        Swag.assert(.target == ref CatchDiscardTarget and .marker == 23)
        CatchDiscardDrops += 1
    }
}

#[Swag.NoInline]
func catchDiscardOwner(succeeds: bool)->CatchDiscardOwner fail
{
    if not succeeds
    {
        fail 7
    }
    return {target: ref CatchDiscardTarget}
}

#[Swag.Inline]
func inlineCatchDiscardOwner(succeeds: bool)->CatchDiscardOwner fail
{
    return try catchDiscardOwner(succeeds)
}

#test
{
    CatchDiscardDrops = 0
    discard catch catchDiscardOwner(false)
    Swag.require(CatchDiscardDrops == 0)
    discard catch catchDiscardOwner(true)
    Swag.require(CatchDiscardDrops == 1)
    discard catch inlineCatchDiscardOwner(false)
    Swag.require(CatchDiscardDrops == 1)
    discard catch inlineCatchDiscardOwner(true)
    Swag.require(CatchDiscardDrops == 2)
    discard catch catchDiscardOwner(false) orelse expect catchDiscardOwner(true)
    Swag.require(CatchDiscardDrops == 3)
}

// Register-sized owners need an address for their destructor too.
struct CatchDiscardSmallOwner
{
    target: *s32
}

impl CatchDiscardSmallOwner
{
    mtd opDrop()
    {
        Swag.assert(.target == ref CatchDiscardTarget)
        CatchDiscardDrops += 1
    }
}

#[Swag.NoInline]
func catchDiscardSmallOwner(succeeds: bool)->CatchDiscardSmallOwner fail
{
    if not succeeds
    {
        fail 7
    }
    return {target: ref CatchDiscardTarget}
}

#test
{
    let before = CatchDiscardDrops
    discard catch catchDiscardSmallOwner(false)
    Swag.require(CatchDiscardDrops == before)
    discard catch catchDiscardSmallOwner(true)
    Swag.require(CatchDiscardDrops == before + 1)
    discard catch catchDiscardSmallOwner(false) orelse expect catchDiscardSmallOwner(true)
    Swag.require(CatchDiscardDrops == before + 2)
}
