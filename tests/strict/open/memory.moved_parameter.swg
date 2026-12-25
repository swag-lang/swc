#global #[Swag.StrictSafety]
using Core

// Wrong refusal: the object came by '#move', so nothing of the caller shows what the function writes in it.

struct Thing
{
    items: Array!{u64}
}

struct Inner
{
    items: Array!{u64}
    #[Swag.View]
    kept: maybe *Thing
}

struct Outer
{
    next: Inner
}

func writtenAfterAMove(object: #move Outer)
{
    var thing = Thing{}
    var first = #move object
    let top   = ref first
    top.next.kept = ref thing
    discard top.next.kept
}
