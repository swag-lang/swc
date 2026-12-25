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

// Another module can run a method by an operator or by an interface, whatever its name is.
struct Ranked
{
    #[Swag.View]
    calls: *Hidden
    rank:  u64
}

impl Ranked
{
    mtd const opCompare(other: Ranked)->s32
    {
        .calls.add("d")
        return .rank <=> other.rank
    }
}

struct Digested
{
    #[Swag.View]
    calls: *Hidden
}

impl IDigest for Digested
{
    mtd const impl digest()->u32
    {
        .calls.add("e")
        return 1
    }
}

impl Hidden
{
    // Wrong: the comparison of the elements adds to the list.
    mtd holdsAcrossASort(ranks: *Array!{Ranked})
        where ends ranks
        where .items.count != 0
    {
        let timer = ref .items[0]
        sortFirst(ranks)
        discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
    }

    // Wrong: so does the method of the interface.
    mtd holdsAcrossADigest(digested: *Digested)
        where .items.count != 0
    {
        let timer = ref .items[0]
        discard digestOf(digested)
        discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
    }
}

// A generic of another module can also name a method of the type that it receives, or a field that leads to one.
struct Measured
{
    #[Swag.View]
    source: *Hidden
}

impl Measured
{
    mtd const measure()->u64
    {
        .source.add("f")
        return 1
    }

    mtd const other()->u64
    {
        .source.add("g")
        return 1
    }
}

struct Owned
{
    #[Swag.View]
    owner: *Measured
}

struct Unnamed
{
    #[Swag.View]
    source: *Hidden
}

impl Unnamed
{
    mtd const unnamedOutside()->u64
    {
        .source.add("h")
        return 1
    }
}

impl Hidden
{
    // Wrong: the generic calls 'measure', which adds to the list.
    mtd holdsAcrossAName(object: *Measured)
        where .items.count != 0
    {
        let timer = ref .items[0]
        discard measured(object)
        discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
    }

    // Wrong: the same through a field that the generic names.
    mtd holdsAcrossAPath(object: *Owned)
        where .items.count != 0
    {
        let timer = ref .items[0]
        discard ownerMeasured(object)
        discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
    }

    // Right: no generic of another module names the only method that adds to the list.
    mtd holdsAcrossAList(objects: *Array!{Unnamed})
        where ends objects
        where .items.count != 0
    {
        let timer = ref .items[0]
        objects.clear()
        discard timer.name.length
    }
}
