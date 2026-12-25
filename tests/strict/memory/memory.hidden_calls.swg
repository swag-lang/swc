#global #[Swag.StrictSafety]
#global public
using Core

// More of a hidden list: what a callee can do with a view of it.

struct Timer
{
    name: String
}

struct Hidden
{
    private spare: u64
    private items: Array!{Timer}
}

struct Given
{
    private items: Array!{Timer}
}

func looksAt(timer: *const Timer)->u64
    where never writes => timer.name.length

func rename(timer: *Timer)
    where ends timer.name
{
    timer.name = String.from("b")
}

private func renameHere(timer: *Timer)
{
    timer.name = String.from("b")
}

impl Hidden
{
    mtd add(name: string)
    {
        .items.add(Timer{String.from(name)})
    }

    private mtd first()->*Timer
        where .items.count != 0
    {
        return ref .items[0]
    }

    // Right: nothing in the loop can come back to the list.
    mtd reads()->u64
    {
        var result: u64
        for ref timer in .items
        {
            timer.name.append("x")
            result += looksAt(timer)
            renameHere(timer)
            result += timer.name.length
        }

        return result
    }

    // Wrong: 'add' is a method like any other.
    mtd holdsAcrossACall()
        where .items.count != 0
    {
        let timer = ref .items[0]
        .add("b")
        discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
    }

    // Wrong: the same through a private function, which the source reads.
    mtd holdsWhatAPrivateFunctionGave()
        where .items.count != 0
    {
        let timer = .first()
        .addsInside()
        discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
    }

    private mtd addsInside()
    {
        .add("c")
    }

    // Right: the view is taken again.
    mtd takesAgain()
        where .items.count != 0
    {
        var timer = ref .items[0]
        .add("b")
        Swag.assert(.items.count != 0)
        timer = ref .items[0]
        discard timer.name.length
    }
}

impl Given
{
    // Wrong: 'rename' would not know that a call ends its parameter, so that the clause is owed.
    mtd add(name: string)
    {
        .items.add(Timer{String.from(name)})     // swc-expected-error {{strict_err_missing_clause}}
    }

    mtd renamesAll()
    {
        for ref timer in .items
        {
            rename(timer)
        }
    }
}
