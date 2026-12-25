#global #[Swag.StrictSafety]
#global private
using Core

// An interface shows its object, so what a method gives shows it too, and a method that ends 'me' ends the object.

struct Thing
{
    name:  String
    value: u32
}

interface IText
{
    mtd const text()->string
        where result from me;
    mtd const size()->u64;
    mtd wipe()
        where ends me;
}

impl IText for Thing
{
    mtd const impl text()->string
        where result from me => .name.toString()

    mtd const impl size()->u64 => .name.length

    mtd impl wipe()
        where ends me
    {
        .name.clear()
    }
}

func ownerChanged()
{
    var thing = Thing{String.from("a"), 1}
    let shown = cast(IText, ref thing)
    let text  = shown.text()
    thing.name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func ownerReplaced()
{
    var thing = Own!{Thing}.create(Thing{String.from("a"), 1})
    let shown = cast(IText, thing.getMutable())
    let text  = shown.text()
    thing = Own!{Thing}{}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func wipedByAMethod()
{
    var thing = Thing{String.from("a"), 1}
    let shown = cast(IText, ref thing)
    let text  = thing.name.toString()
    shown.wipe()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func converted()
{
    var thing        = Thing{String.from("a"), 1}
    let shown: IText = ref thing
    let text         = shown.text()
    thing.name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

struct Kept
{
    #[Swag.View]
    shown: IText
}

func inAField()
{
    var thing = Thing{String.from("a"), 1}
    let kept  = Kept{cast(IText, ref thing)}
    let text  = kept.shown.text()
    thing.name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

public func wipesTheObject(thing: *Thing)
{
    let shown = cast(IText, thing)
    shown.wipe()     // swc-expected-error {{strict_err_missing_clause}}
}

public func wipesTheParameter(shown: IText)
{
    shown.wipe()     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: a method that ends nothing.
func readBetween()
{
    var thing = Thing{String.from("a"), 1}
    let shown = cast(IText, ref thing)
    let text  = shown.text()
    discard shown.size()
    discard text.count
}

// Right: the object is another one.
func otherObject()
{
    var one   = Thing{String.from("a"), 1}
    var two   = Thing{String.from("b"), 2}
    let shown = cast(IText, ref one)
    let text  = shown.text()
    two.name.clear()
    discard text.count
}

// Right: the signature says it.
public func wipesSaid(shown: IText)
    where ends shown
{
    shown.wipe()
}
