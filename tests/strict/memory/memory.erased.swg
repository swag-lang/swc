#global #[Swag.StrictSafety]
#global private
using Core

// The calls of a function with an erased parameter share one body, which reads the parameter as its bound. Each call is still judged
// with its own arguments, and the body once for all of them.

struct Base
{
    name: String
}

struct First
{
    using base: Base
    number:     u32
}

struct Second
{
    using base: Base
    #[Swag.View]
    shown: string
}

func textOf!{T is Base}(of: *const T)->string
    where result from of => of.name.toString()

func rename!{T is Base}(of: *T)
    where ends of.name
{
    of.name.clear()
}

func renameUnsaid!{T is Base}(of: *T)
{
    of.name.clear()
}

public func renameWithoutClause!{T is Base}(of: *T)
{
    of.name.clear()     // swc-expected-error {{strict_err_missing_clause}}
}

func release!{T is Base}(slot: *T)
    where ends any T
{
    slot.name = String{}
}

func handOver!{T is Base}(of: *T, call: func(*T))
{
    call(of)
}

func firstRenamed()
{
    var one  = First{Base{String.from("a")}, 1}
    let text = textOf(ref one)
    rename(ref one)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func firstRenamedUnsaid()
{
    var one  = First{Base{String.from("a")}, 1}
    let text = textOf(ref one)
    renameUnsaid(ref one)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func firstReleased(one: *First)
    where ends any First
{
    let text = textOf(one)
    release(one)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func called()
{
    var one = First{Base{String.from("a")}, 1}
    handOver(ref one, func(it) { it.name.clear(); })     // swc-expected-error {{strict_err_missing_clause}}
    renameWithoutClause(ref one)
}

// Right: the same functions with another type and other places.
func secondRenamed()
{
    let owner = String.from("b")
    var one   = Second{Base{String.from("a")}, owner.toString()}
    var other = Second{Base{String.from("c")}, ""}
    let text  = textOf(ref one)
    rename(ref other)
    discard text.count
    rename(ref one)
    renameUnsaid(ref one)
    discard one.shown.count
}

// Right.
func calledRight()
{
    var one = Second{Base{String.from("a")}, ""}
    handOver(ref one, func(it) { it.shown = "b"; })
    renameWithoutClause(ref one)
}
