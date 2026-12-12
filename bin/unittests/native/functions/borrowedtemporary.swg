#global private

struct Owner
{
    drops: *u32
    text:  string
}

impl Owner
{
    mtd opDrop() { deref .drops += 1 }

    #[Swag.Implicit]
    mtd const opCast()->string => .text
}

#[Swag.Inline]
func makeOwner(drops: *u32)->Owner => {drops, text: "owned"}

#[Swag.NoInline]
func makeFallibleOwner(drops: *u32, rejected: bool)->Owner fail
{
    if rejected
    {
        fail 17_s32
    }
    return {drops, text: "owned"}
}

#[Swag.NoInline]
func readOwner(owner: Owner, before: u32, rejected: bool)->u64 fail
{
    Swag.require(deref owner.drops == before)
    if rejected
    {
        fail 23_s32
    }
    return owner.text.count
}

#[Swag.NoInline]
func readText(text: string, drops: *u32, before: u32, rejected: bool)->u64 fail
{
    Swag.require(deref drops == before)
    if rejected
    {
        fail 29_s32
    }
    return text.count
}

#test
{
    var drops: u32
    let count = expect readOwner(makeOwner(ref drops), 0, false)
    Swag.require(count == 5 and drops == 1)
    var outcome: Swag.Error
    discard catch readOwner(makeOwner(ref drops), 1, true) into outcome
    Swag.require(outcome.value() != null and drops == 2)
}

#test
{
    var drops: u32
    let count = expect readText(expect (makeFallibleOwner(ref drops, false)), ref drops, 0, false)
    Swag.require(count == 5 and drops == 1)
    var outcome: Swag.Error
    discard catch readText(expect makeFallibleOwner(ref drops, false), ref drops, 1, true) into outcome
    Swag.require(outcome.value() != null and drops == 2)
}
