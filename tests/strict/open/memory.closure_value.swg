#global #[Swag.StrictSafety]
#global private
using Core

// A closure does the same thing under another name, in a field, in a list or in a task, and gives or keeps what it captured.

struct Button
{
    #[Swag.View]
    onClick: maybe func||()
}

struct Holder
{
    #[Swag.View]
    text: string
}

func copied()
{
    var name  = String.from("a")
    let text  = name.toString()
    let clear = func|ref name|() { name.clear(); }
    let again = clear
    again()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func inAField()
{
    var name   = String.from("a")
    let text   = name.toString()
    let button = Button{func|ref name|() { name.clear(); }}
    button.onClick!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func inAList()
{
    var name = String.from("a")
    let text = name.toString()
    var all: Array!{func||()}
    all.add(func|ref name|() { name.clear(); })
    all[0]()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func inAClosure()
{
    var name  = String.from("a")
    let text  = name.toString()
    var clear = func|ref name|() { name.clear(); }
    let again = func|ref clear|() { clear(); }
    again()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func givesItsCapture()
{
    var name = String.from("a")
    let give = func|ref name|()->string { return name.toString(); }
    let text = give()
    name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func givesItsArgument()
{
    var name = String.from("a")
    let same = func||(text: string)->string => text
    let text = same(name.toString())
    name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func endsItsArgument()
{
    var name  = String.from("a")
    let text  = name.toString()
    let clear = func||(other: *String) { other.clear(); }
    clear(ref name)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func keepsInACapture()
{
    var kept = ""
    var name = String.from("a")
    let keep = func|ref kept, ref name|() { kept = name.toString(); }
    keep()
    name.clear()
    discard kept.count     // swc-expected-error {{strict_err_ended_view}}
}

func keepsInATask() fail
{
    var kept = ""
    var name = String.from("a")
    var group: Swag.TaskGroup
    group.spawn(func|ref kept, const name|() { kept = name.toString(); })
    try group.join()
    name.clear()
    discard kept.count     // swc-expected-error {{strict_err_ended_view}}
}

public func keepsAParameter(holder: *Holder, text: string)
{
    let keep = func|holder, text|() { holder.text = text; }
    keep()     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: they are called after the last read.
func readBefore()
{
    var name  = String.from("a")
    let text  = name.toString()
    let clear = func|ref name|() { name.clear(); }
    let again = clear
    discard text.count
    again()
}

// Right: the closure changes another variable.
func otherVariable()
{
    var name   = String.from("a")
    var other  = String.from("b")
    let text   = name.toString()
    let button = Button{func|ref other|() { other.clear(); }}
    button.onClick!()
    discard text.count
}
