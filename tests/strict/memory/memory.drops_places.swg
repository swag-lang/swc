#global #[Swag.StrictSafety]
#global private
using Core

// `drops T` ends what the old values own, and leaves the places that had them.

func exchange!{T}(left, right: *T)
    where drops T
{
    var other = #move deref left
    deref left  = #move deref right
    deref right = #move other
}

public struct Pair!{T}
{
    first, second: T
}

impl Pair
{
    public mtd set(value: T)
        where drops T
    {
        .first = value
    }

    public mtd fill(value: T)
        where drops T
    {
        .first  = value
        .second = value
    }

    public mtd setUnsaid(value: T)
    {
        .first = value     // swc-expected-error {{strict_err_missing_clause}}
    }
}

func use(value: u32)
{
    discard value
}

func textOfTheOld()
{
    var pair: Pair!{String}
    pair.first = String.from("ab")
    let text = pair.first.toString()
    pair.set(String.from("cd"))
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func textAfterFill()
{
    var pair: Pair!{String}
    pair.second = String.from("ab")
    let text = pair.second.toString()
    pair.fill(String.from("cd"))
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func textAfterExchange()
{
    var one  = String.from("ab")
    var two  = String.from("cd")
    let text = one.toString()
    exchange(ref one, ref two)
    two.clear()
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func unsaid()
{
    var pair: Pair!{String}
    pair.setUnsaid(String.from("cd"))
}

// Right: the place of the value stays, with the new one.
func placeOfTheOld()
{
    var pair: Pair!{String}
    let first = ref pair.first
    pair.set(String.from("cd"))
    if first.toString().count
    {
        use(first.toString()[0])
    }
}

// Right: a number owns nothing.
func numbers()
{
    var pair: Pair!{u32}
    let first = ref pair.first
    pair.set(3)
    pair.fill(4)
    use(deref first)
}

// Right: the same, for two elements of a slice.
func elements(values: [..] u32)
    where values.count > 1
{
    let first = ref values[0]
    exchange(ref values[0], ref values[1])
    use(deref first)
}

// Right: the text belongs to another one.
func another()
{
    var pair:  Pair!{String}
    var other: Pair!{String}
    other.first = String.from("ab")
    let text = other.first.toString()
    pair.set(String.from("cd"))
    if text.count
    {
        use(text[0])
    }
}
