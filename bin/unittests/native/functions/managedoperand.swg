#global private

struct Owner
{
    dropCount: maybe *u32
    copyCount: maybe *u32
    value:     s64
}

impl Owner
{
    mtd opDrop()
    {
        if .value
        {
            deref (unwrap .dropCount) += 1
        }
    }

    mtd opPostCopy() { deref (unwrap .copyCount) += 1 }
}

#[Swag.NoInline]
func buildOwner(dropCount, copyCount: *u32, ready: bool)->Owner fail
{
    if not ready
    {
        fail 17_s32
    }

    return {dropCount, copyCount, value: 42}
}

#[Swag.NoInline]
func readOwner(owner: Owner, before: u32)->s64
{
    Swag.require(deref (unwrap owner.dropCount) == before)
    return owner.value
}

#[Swag.NoInline]
func tryReadOwner(dropCount, copyCount: *u32, ready: bool)->s64 fail
{
    let before = deref dropCount
    return readOwner(try buildOwner(dropCount, copyCount, ready), before)
}

#[Swag.NoInline]
func storeOwner(destination: *Owner, owner: #fwd Owner)
{
    deref destination = #nodrop #fwd owner
}

#test
{
    var drops:  u32
    var copies: u32
    let value = readOwner(expect (buildOwner(ref drops, ref copies, true)), 0)
    Swag.require(value == 42)
    Swag.require(drops == 1 and copies == 0)
}

#test
{
    var drops:  u32
    var copies: u32
    let failed = catch tryReadOwner(ref drops, ref copies, false) orelse -1
    Swag.require(failed == -1)
    Swag.require(drops == 0 and copies == 0)
    let value = expect tryReadOwner(ref drops, ref copies, true)
    Swag.require(value == 42)
    Swag.require(drops == 1 and copies == 0)
}

#test
{
    var drops:  u32
    var copies: u32
    scope
    {
        var owner: Owner
        storeOwner(ref owner, expect (buildOwner(ref drops, ref copies, true)))
        Swag.require(owner.value == 42)
        Swag.require(drops == 0 and copies == 0)
    }
    Swag.require(drops == 1 and copies == 0)
}

#[Swag.NoInline]
func buildNumber(ready: bool)->s64 fail
{
    if not ready
    {
        fail 23_s32
    }

    return 17
}

#[Swag.NoInline]
func readManagedArguments(dropCount, copyCount: *u32, ready: bool)->s64 fail
{
    return readOwner(try buildOwner(dropCount, copyCount, true), 0) + try buildNumber(ready)
}

#test
{
    var drops:  u32
    var copies: u32
    let aborted = catch readManagedArguments(ref drops, ref copies, false) orelse -1
    Swag.require(aborted == -1)
    Swag.require(drops == 1 and copies == 0)
}
