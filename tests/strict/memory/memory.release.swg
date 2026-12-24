#global #[Swag.StrictSafety]
#global private
using Core

// The content of a collection is released, moved or replaced while something still shows it.

func use(text: string)->u64 => text.count

func releasedByClear()
{
    var names: Array!{String}
    names.add(String.from("a"))
    let first = names[0].toString()
    names.clear()
    discard use(first)     // swc-expected-error {{strict_err_ended_view}}
}

func releasedByGrowth()
{
    var names: Array!{String}
    names.add(String.from("a"))
    let first = ref names[0]
    names.add(String.from("b"))
    discard first.length     // swc-expected-error {{strict_err_ended_view}}
}

func replacedByAssignment()
{
    var names: Array!{u32}
    var other: Array!{u32}
    names.add(1)
    let all = names.toSlice()
    names = #move other
    discard all[0]     // swc-expected-error {{strict_err_ended_view}}
}

func releasedInOneBranch(isDone: bool)
{
    var name = String.from("a")
    let text = name.toString()
    if isDone
    {
        name.clear()
    }

    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the view is taken again.
func takenAgain()
{
    var names: Array!{String}
    names.add(String.from("a"))
    var first = names[0].toString()
    discard use(first)
    names.add(String.from("b"))
    first = names[0].toString()
    discard use(first)
}

// Right: nothing reads the view after the release.
func readBefore()
{
    var name = String.from("a")
    let text = name.toString()
    discard use(text)
    name.clear()
}

// Right: the branch that releases never comes back.
func releasedOnTheWayOut(isDone: bool)->u64
{
    var name = String.from("a")
    let text = name.toString()
    if isDone
    {
        name.clear()
        return 0
    }

    return use(text)
}

// Right: only another object ends.
func releasedOther()
{
    var left  = String.from("a")
    var right = String.from("b")
    let text  = left.toString()
    right.clear()
    discard use(text)
}

// Right: an element changes, and nothing ends.
func changedInPlace()
{
    var values: Array!{u32}
    values.add(1)
    let first = ref values[0]
    values[0]   = 2
    deref first += 1
}
