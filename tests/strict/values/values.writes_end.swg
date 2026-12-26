#global #[Swag.StrictSafety]
#global public
using Core

// A value that ends can be written by its own `opDrop`, since nobody sees it any more.

var g_Ended: Swag.AtomicValue!{u32}

struct Holder
{
    count: u32
}

impl Holder
{
    // Right.
    mtd opDrop()
        where never writes
    {
        .count = 0
    }
}

func endsInPlace(holder: *Holder)
    where ends holder
    where never writes
{
    #[Swag.Trusted("The caller gives the value up")]
    {
        Swag.drop(holder)     // swc-expected-error {{strict_err_effect}}
    }
}

struct Counted
{
    count: u32
}

impl Counted
{
    mtd opDrop()
        where never writes
    {
        discard g_Ended.add(1)     // swc-expected-error {{strict_err_effect}}
    }
}

struct Silent
{
    count: u32
}

impl Silent
{
    mtd opDrop() { discard g_Ended.add(1); }
}

func endsWhatSaysNothing()->u32
    where never writes
{
    let silent = Silent{5}
    return silent.count     // swc-expected-error {{strict_err_effect}}
}

func endsWhatTheCallerHas(holder: *Holder)
    where ends holder
    where never writes
{
    deref holder = Holder{1}     // swc-expected-error {{strict_err_effect}}
}

// Right: the text ends with the function.
func lengthOf(name: string)->u64
    where never writes
{
    let text = String.from(name)
    return text.length
}

// Right.
func countOf()->u32
    where never writes
{
    let holder = Holder{5}
    return holder.count
}
