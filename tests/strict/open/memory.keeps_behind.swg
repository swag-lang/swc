#global #[Swag.StrictSafety]
#global private
using Core

// A view that a function leaves behind a view of its argument is not in what the clause names: the clause has to name that place.

struct Plain
{
    #[Swag.View]
    text: string = ""
}

func use(value: u32)
{
    discard value
}

struct Way
{
    #[Swag.View]
    plain: *Plain
}

func fillsWay(way: *Way, name: *String)
    where way keeps name
{
    way.plain.text = name.toString()     // swc-expected-error {{strict_err_escaping_view}}
}

func throughAWay()
{
    var name  = String.from("ab")
    var plain = Plain{""}
    var way   = Way{ref plain}
    fillsWay(ref way, ref name)
    name.clear()
    use(plain.text[0])
}
