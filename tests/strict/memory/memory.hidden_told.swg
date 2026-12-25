#global #[Swag.StrictSafety]
#global public
using Core

// A function of the module that says what it does shows by itself what is hidden in what it receives. The one that calls it only shows
// the places that it gives.
struct Anim
{
    text: String
}

struct Animator
{
    runs:   Array!{Anim}
    nextId: u32
}

struct Event
{
    #[Swag.View]
    from: maybe *Pane
    #[Swag.View]
    anim: maybe *Anim
    args: Array!{String}
}

struct Pane
{
    animator: Animator
    names:    Array!{String}
    #[Swag.View]
    parent:   maybe *Pane
}

impl Pane
{
    mtd send(evt: *Event)
        where evt keeps me
    {
        evt.from = me
        if .parent
        {
            .parent.receive(evt)
        }
    }

    mtd receive(evt: *Event)
        where never writes
    {
        discard evt.args.count
    }

    mtd command()
    {
        var evt = Event{}
        .send(ref evt)
        .send(ref evt)
    }

    // Right: nothing shows the lists.
    mtd hide()
    {
        .animator.runs.clear()
        .names.clear()
    }
}

struct Bench
{
    anims: Array!{Anim}
    more:  Array!{Anim}
    last:  Array!{Anim}
}

struct Choice
{
    #[Swag.View]
    anims: Array!{*Anim}
}

func pick(evt: *Event, choice: *Choice)
    where evt keeps choice
{
    if not choice.anims.isEmpty()
    {
        evt.anim = choice.anims[0]
    }
}

func keepOne(evt: *Event, anim: *Anim)
    where evt keeps anim
{
    evt.anim = anim
}

impl Bench
{
    // The caller of this function has a view of `anims`, by a function that only receives a list of views.
    mtd choose(evt: *Event)
        where evt keeps me
    {
        var choice: Choice
        choice.anims.add(ref .anims[0])
        pick(evt, ref choice)
    }

    mtd clearAnims()
    {
        .anims.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    // It has one of `more`, by a function that receives the element.
    mtd chooseMore(evt: *Event)
        where evt keeps me
    {
        keepOne(evt, ref .more[0])
    }

    mtd clearMore()
    {
        .more.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    // Right: nothing shows this one.
    mtd clearLast()
    {
        .last.clear()
    }
}
