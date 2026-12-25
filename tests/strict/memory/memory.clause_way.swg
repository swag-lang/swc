#global #[Swag.StrictSafety]
#global private
using Core

// A clause names the objects behind one field. It says nothing of those of another parameter or field that a variable can also have.

struct Item
{
    public text: String
}

struct Slot
{
    #[Swag.Owns]
    public item: *Item
}

impl Slot
{
    mtd opDrop()
        where ends .item
        where drops Item
    {
        Memory.delete(.item)
    }
}

func change(s: *Slot)
    where ends s.item.text
{
    s.item.text.append("a")
}

func changesOneOfTwo(s, other: *Slot, b: bool)
    where ends s.item.text
{
    let p = b ? s : other
    change(p)     // swc-expected-error {{strict_err_missing_clause}}
}

func writesOneOfTwo(s, other: *Slot, b: bool)
    where ends s.item.text
{
    let p = b ? s : other
    p.item.text.append("a")     // swc-expected-error {{strict_err_missing_clause}}
}

func writesTheObject(s, other: *Slot, b: bool)
    where ends s.item.text
{
    let p = b ? s.item : other.item
    p.text.append("a")     // swc-expected-error {{strict_err_missing_clause}}
}

// Right
func saysBoth(s, other: *Slot, b: bool)
    where ends s.item.text
    where ends other.item.text
{
    let p = b ? s : other
    p.item.text.append("a")
    change(p)
}

// Right
func readsItTwice(s: *Slot, b: bool)
    where ends s.item.text
{
    var p = s
    var q = p.item
    if b
    {
        q = s.item
    }

    q.text.append("a")
    change(p)
}

struct Pair
{
    a, b: Slot
}

func writesOneField(two: *Pair, b: bool)
    where ends two.a.item.text
{
    let p = b ? ref two.a : ref two.b
    p.item.text.append("a")     // swc-expected-error {{strict_err_missing_clause}}
}

func writesTheObjectOfOneField(two: *Pair, b: bool)
    where ends two.a.item.text
{
    let p = b ? two.a.item : two.b.item
    p.text.append("a")     // swc-expected-error {{strict_err_missing_clause}}
}

func givesOneField(two: *Pair, b: bool)
    where ends two.a.item.text
{
    change(b ? ref two.a : ref two.b)     // swc-expected-error {{strict_err_missing_clause}}
}

struct HiddenItem
{
    text: String
}

// Right: nothing shows the text of either.
func changesHidden(s, other: *HiddenItem, b: bool)
{
    let p = b ? s : other
    p.text.append("a")
}

func changesHiddenWhileHeld(s, other: *HiddenItem, b: bool)->u64
{
    let text = other.text.toString()
    changesHidden(s, other, b)
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}
