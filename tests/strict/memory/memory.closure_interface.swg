#global #[Swag.StrictSafety]
#global private
using Core

// A closure that captured an interface can end the object that the interface was made from, as one that captured its address does.

interface IWipe
{
    mtd wipe()
        where ends me;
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
}

struct Holder
{
    #[Swag.View]
    what: IWipe
}

func use(value: u32)
{
    discard value
}

func runs(body: func||())
{
    body()
}

func byValue()
{
    var item  = Item{String.from("ab")}
    var shown = cast(IWipe, ref item)
    let wipe  = func|shown|() { shown.wipe(); }
    let text  = item.name.toString()
    wipe()
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func byAddress()
{
    var item  = Item{String.from("ab")}
    var shown = cast(IWipe, ref item)
    let wipe  = func|ref shown|() { shown.wipe(); }
    let text  = item.name.toString()
    wipe()
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func madeInside()
{
    var item  = Item{String.from("ab")}
    var shown = ref item
    let wipe  = func|shown|() { cast(IWipe, shown).wipe(); }
    let text  = item.name.toString()
    wipe()
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func inAStruct()
{
    var item  = Item{String.from("ab")}
    var shown = Holder{cast(IWipe, ref item)}
    let wipe  = func|shown|() { shown.what.wipe(); }
    let text  = item.name.toString()
    wipe()
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func givenToACall()
{
    var item  = Item{String.from("ab")}
    var shown = cast(IWipe, ref item)
    let text  = item.name.toString()
    runs(func|shown|() { shown.wipe(); })
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the text is taken after the call.
func takenAfter()
{
    var item  = Item{String.from("ab")}
    var shown = cast(IWipe, ref item)
    let wipe  = func|shown|() { shown.wipe(); }
    wipe()
    let text = item.name.toString()
    if text.count
    {
        use(text[0])
    }
}
