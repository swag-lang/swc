#global #[Swag.StrictSafety]
using Core

// An object that came by '#move' belongs to the function: what the function writes in it is not the caller's. What the object showed
// before still belongs to the caller.

struct Thing
{
    public items: Array!{u64}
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

// Wrong: the thing that the object shows is the caller's.
func endsWhatItShowed(object: #move Outer)
{
    var first = #move object
    if first.next.kept
    {
        first.next.kept.items.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Wrong: the field shows the variable or the thing of the caller.
func endsOneOfTwo(object: #move Outer, isOwn: bool)
{
    var thing = Thing{}
    var first = #move object
    if isOwn
    {
        first.next.kept = ref thing
    }

    if first.next.kept
    {
        first.next.kept.items.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }
}

struct HiddenThing
{
    items: Array!{u64}
}

struct HiddenHolder
{
    #[Swag.View]
    kept: maybe *HiddenThing
}

// Right: the thing is the caller's, and nothing shows its list.
func endsWhatIsHidden(object: #move HiddenHolder)
{
    var first = #move object
    if first.kept
    {
        first.kept.items.clear()
    }
}

func endsWhileHeld(thing: *HiddenThing)
{
    let item   = ref thing.items[0]
    var holder = HiddenHolder{thing}
    endsWhatIsHidden(#move holder)
    discard deref item     // swc-expected-error {{strict_err_ended_view}}
}
