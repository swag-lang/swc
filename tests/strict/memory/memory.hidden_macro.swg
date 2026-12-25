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

// The same for a generic function that this module never calls.
struct Generic
{
    private entries: Array!{Timer}
}

func firstOf!{T}(list: *Generic, value: T)->*Timer
    where result from list
    where list.entries.count != 0
{
    discard value
    return ref list.entries[0]
}

impl Generic
{
    mtd add(name: string)
    {
        .entries.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// The same when it calls a private function that shows the list.
struct Behind
{
    private timers: Array!{Timer}
}

private func firstBehind(list: *Behind)->*Timer
    where result from list
    where list.timers.count != 0 => ref list.timers[0]

func lengthBehind!{T}(list: *Behind, value: T)->u64
    where list.timers.count != 0
{
    discard value
    return firstBehind(list).name.length
}

impl Behind
{
    mtd add(name: string)
    {
        .timers.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }
}
