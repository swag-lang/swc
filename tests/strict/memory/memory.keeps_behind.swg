#global #[Swag.StrictSafety]
#global private
using Core

// A view that a function leaves behind a view of its argument is not in what the clause names: the clause has to name that place.

public struct Plain
{
    #[Swag.View]
    text: string = ""
}

func use(value: u32)
{
    discard value
}

public struct Way
{
    #[Swag.View]
    plain: *Plain
}

public func fillsWay(way: *Way, name: *String)
    where way keeps name
{
    way.plain.text = name.toString()     // swc-expected-error {{strict_err_missing_clause}}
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

// Right: the clause names the field that leads there.
public func fillsPlain(way: *Way, name: *String)
    where way.plain keeps name
{
    way.plain.text = name.toString()
}

func throughTheField()
{
    var name  = String.from("ab")
    var plain = Plain{""}
    var way   = Way{ref plain}
    fillsPlain(ref way, ref name)
    name.clear()
    use(plain.text[0])     // swc-expected-error {{strict_err_ended_view}}
}
