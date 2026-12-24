#global private

struct Owner
{
    drops: *u32
    text:  string
}

impl Owner
{
    mtd opDrop() { deref .drops += 1 }
}

#[Swag.NoInline]
func makeOwner(drops: *u32)->Owner
{
    return {drops, text: "owned"}
}

#[Swag.NoInline]
func borrowText(owner: Owner, ready: bool)->string fail
{
    if not ready
    {
        fail 17_s32
    }

    return owner.text
}

#[Swag.NoInline]
func readText(text: string, drops: *u32, before: u32)->u64
{
    Swag.require(deref drops == before)
    return text.count
}

#[Swag.NoInline]
func readThroughTry(drops: *u32, ready: bool)->u64 fail
{
    let before = deref drops
    return readText(try borrowText(makeOwner(drops), ready), drops, before)
}

#test
{
    var drops: u32
    let count = expect readThroughTry(ref drops, true)
    Swag.require(count == 5)
    Swag.require(drops == 1)
}

#test
{
    var drops: u32
    let count = catch readThroughTry(ref drops, false) orelse 0
    Swag.require(count == 0)
    Swag.require(drops == 1)
}
