#global #[Swag.StrictSafety]
#global private
using Core

// A '#run' block whose value is known leaves no code behind: there is nothing to check, and the functions that it calls are checked.

func countOf(extra: u32)->u32
{
    var name = String.from("a")
    let text = name.toString()
    name.clear()
    return cast(u32, text.count) + extra     // swc-expected-error {{strict_err_ended_view}}
}

// Right.
func lengthOf(extra: u32)->u32
{
    let name = String.from("a")
    return cast(u32, name.length) + extra
}

const Counted = #run {
    var name = String.from("abc")
    name.append("d")
    return cast(u32, name.length)
}

func values()->u32 => Counted + #run lengthOf(2)
