#global #[Swag.StrictSafety]
#global private
using Core

// What a turn ends is ended for the next one too, and an origin can come late.

func use(text: string)->u64 => text.count

func endedByTheTurnBefore()
{
    var name = String.from("a")
    let text = name.toString()
    for _ in 2
    {
        discard use(text)     // swc-expected-error {{strict_err_ended_view}}
        name.clear()
    }
}

func comesLate()
{
    var list: Array!{String}
    list.add(String.from("a"))
    var a = ""
    var b = ""
    var c = ""
    for _ in 4
    {
        discard use(a)     // swc-expected-error {{strict_err_ended_view}}
        a = b     // swc-expected-error {{strict_err_ended_view}}
        b = c     // swc-expected-error {{strict_err_ended_view}}
        c = list[0].toString()
        list.clear()
        list.add(String.from("b"))
    }
}

func changedWhileVisited()
{
    var names: Array!{String}
    names.add(String.from("a"))
    for ref name in names     // swc-expected-error@+0..+3 {{strict_err_ended_view}}
    {
        names.add(String.from(name.toString()))
    }
}

func readAfterAnExit(count: u64)
{
    var name = String.from("a")
    let text = name.toString()
    for i in count
    {
        if i == 3
        {
            name.clear()
            break
        }
    }

    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: each turn takes its own view.
func takenByEachTurn()
{
    var name = String.from("a")
    for _ in 4
    {
        let text = name.toString()
        discard use(text)
        name.clear()
        name.append("b")
    }
}

// Right: the release leaves the loop with it.
func releasedOnce()
{
    var name = String.from("a")
    let text = name.toString()
    for i in 4
    {
        discard use(text)
        if i == 2
        {
            name.clear()
            break
        }
    }
}

// Right: elements change while they are visited, and none ends.
func changedInPlace()
{
    var values: Array!{u32}
    values.add(1)
    for ref value in values
    {
        deref value += 1
    }
}

// Right: the index finds the element again.
func grownByIndex()
{
    var names: Array!{String}
    names.add(String.from("a"))
    for i in names.count
    {
        let copy = names[i]
        names.add(copy)
    }
}
