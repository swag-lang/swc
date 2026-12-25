#global #[Swag.StrictSafety]
#global private
using Core

// What a function without a clause ends through an interface is known by its callers, however far this interface is.

interface IWipe
{
    mtd wipe()
        where ends me;

    mtd size()->u64;
}

struct Item
{
    name: String
}

impl IWipe for Item
{
    mtd impl wipe()
        where ends me
    {
        .name.clear()
    }

    mtd impl size()->u64
    {
        return .name.toString().count
    }
}

struct Holder
{
    #[Swag.View]
    what: IWipe
}

struct Outer
{
    #[Swag.View]
    holder: *Holder
}

func use(value: u32)
{
    discard value
}

func wipesDirect(shown: IWipe)
{
    shown.wipe()
}

func wipesField(holder: *Holder)
{
    holder.what.wipe()
}

func wipesDeep(outer: *Outer)
{
    outer.holder.what.wipe()
}

func measuresDeep(outer: *Outer)->u64
{
    return outer.holder.what.size()
}

func afterDirect()
{
    var item = Item{String.from("ab")}
    let text = item.name.toString()
    wipesDirect(ref item)
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func afterField()
{
    var item   = Item{String.from("ab")}
    var holder = Holder{ref item}
    let text   = item.name.toString()
    wipesField(ref holder)
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func afterDeep()
{
    var item   = Item{String.from("ab")}
    var holder = Holder{ref item}
    var outer  = Outer{ref holder}
    let text   = item.name.toString()
    wipesDeep(ref outer)
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func afterClosure()
{
    var item   = Item{String.from("ab")}
    var holder = Holder{ref item}
    var outer  = Outer{ref holder}
    let shown  = ref outer
    let wipe   = func|shown|() { shown.holder.what.wipe(); }
    let text   = item.name.toString()
    wipe()
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

// Right: another object ends.
func another()
{
    var item   = Item{String.from("ab")}
    var other  = Item{String.from("cd")}
    var holder = Holder{ref other}
    var outer  = Outer{ref holder}
    let text   = item.name.toString()
    wipesDeep(ref outer)
    use(text[0])
}

// Right: nothing ends.
func measured()
{
    var item   = Item{String.from("ab")}
    var holder = Holder{ref item}
    var outer  = Outer{ref holder}
    let text   = item.name.toString()
    if measuresDeep(ref outer) != 0
    {
        use(text[0])
    }
}
