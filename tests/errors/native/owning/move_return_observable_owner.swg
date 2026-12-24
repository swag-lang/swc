#global private

struct Owner
{
    drops: *u32
    pad:   [3] u64
}

impl Owner
{
    mtd opDrop() { deref .drops += 1 }
}

struct Holder
{
    owner: Owner
}

func returnThroughClosure(drops: *u32)->Owner
{
    var owner = Owner{drops}
    let take  = func|ref owner|()->Owner
    {
        return #move owner     // swc-expected-error {{sema_err_move_source_no_default}}
    }
    return take()
}

func returnWithDefer(drops: *u32, observed: *u32)->Owner
{
    var owner = Owner{drops}
    defer { deref observed = deref owner.drops }
    return #move owner     // swc-expected-error {{sema_err_move_source_no_default}}
}

func returnNested(holder: *Holder)->Owner
{
    return #move (#move holder.owner)     // swc-expected-error {{sema_err_move_source_no_default}}
}

#test
{
    var drops: u32
    discard returnThroughClosure(ref drops)
}

#test
{
    var drops:    u32
    var observed: u32
    discard returnWithDefer(ref drops, ref observed)
}

#test
{
    var drops: u32
    var holder = Holder{owner: Owner{drops: ref drops}}
    discard returnNested(ref holder)
}
