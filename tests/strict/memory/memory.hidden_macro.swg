#global #[Swag.StrictSafety]
#global public
using Core

// A list whose field a public macro names is not hidden: the code of the macro runs in the modules that call it.

struct Timer
{
    name: String
}

struct Named
{
    private items: Array!{Timer}
}

// The code of a macro runs where it is called, which can be another module.
#[Swag.Macro]
func eachNamed(list: *Named)
{
    for ref timer in list.items
    {
        discard timer.name.length
    }
}

impl Named
{
    mtd add(name: string)
    {
        .items.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}
