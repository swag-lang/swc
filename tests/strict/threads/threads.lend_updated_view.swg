#global #[Swag.StrictSafety]
#global private
using Core

// A view that is replaced by a part of itself shows the same storage as before, not its own variable.

func same(text: string)->string
    where result from text => text

struct Shown
{
    #[Swag.View]
    text: string
}

func shows(shown: *Shown, text: string)
    where shown keeps text
{
    shown.text = text
}

func ofAnInnerOwner() fail
{
    var text = "a"
    var group: Swag.TaskGroup
    scope
    {
        let name = String.from("ab")
        text = name.toString()
        text = same(text)
        group.spawn(func|text|() { discard text.count + #wrap 1; })     // swc-expected-error {{strict_err_escaping_view}}
    }

    try group.join()
}

// Right.
func updatedBefore() fail
{
    let name = String.from("ab")
    var text = name.toString()
    text = same(text)
    var group: Swag.TaskGroup
    group.spawn(func|text|() { discard text.count + #wrap 1; })
    try group.join()
}

// Right: the task had its copy of the view, and ended.
func updatedAfter() fail
{
    let name = String.from("ab")
    var text = name.toString()
    var group: Swag.TaskGroup
    group.spawn(func|text|() { discard text.count + #wrap 1; })
    try group.join()
    text = same(text)
    discard text.count
}

// Right.
func updatedInAStruct() fail
{
    let name  = String.from("ab")
    var shown = Shown{name.toString()}
    shows(ref shown, shown.text)
    var group: Swag.TaskGroup
    group.spawn(func|shown|() { discard shown.text.count + #wrap 1; })
    try group.join()
}
