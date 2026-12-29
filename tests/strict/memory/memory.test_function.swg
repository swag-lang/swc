#global #[Swag.StrictSafety]
#global private
using Core

// Nothing names a `#test`, so that it says no clause: the compiler reads what it ends in its body, as for a private function.

struct Field
{
    text: String
}

struct Kept
{
    all: Array!{Field}
}

func forget(kept: *Kept)
    where ends any Array!{Field}
    where ends kept.all
{
    kept.all.clear()
}

// Right: the call ends lists that a caller could have views of, and nobody calls the test.
#test
{
    var kept: Kept
    forget(ref kept)
    Swag.assert(kept.all.count == 0)
}

// Wrong: the body still has to take its views again.
#test
{
    var kept: Kept
    kept.all.add({})
    let first = ref kept.all[0]
    forget(ref kept)
    Swag.assert(first.text.isEmpty())     // swc-expected-error {{strict_err_ended_view}}
}
