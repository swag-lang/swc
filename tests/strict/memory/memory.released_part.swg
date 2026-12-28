#global #[Swag.StrictSafety]
#global private
using Core

// Only a whole object can be released, or given to an owner that releases it: the rest would stay, and the size would be wrong.

struct Base
{
    id: u64
}

struct Page
{
    name:  String
    count: u64
}

struct Derived
{
    using base: Base
    page:       Page
}

struct Two
{
    id:     u64
    second: Base
}

struct Pile
{
    #[Swag.Owns]
    all: Array!{*Base}
    #[Swag.Owns]
    one: maybe *Base
}

impl Pile
{
    mtd opDrop()
        where ends .all
        where ends .one
        where drops Base
    {
        while .all.count
        {
            Memory.delete(.all.popBack())
        }

        if let one = .one
        {
            Memory.delete(one)
        }
    }
}

func givesAPart(pile: *Pile)
    where ends pile.all
{
    let whole = Memory.new!{Derived}()
    pile.all.add(ref whole.base)     // swc-expected-error {{strict_err_escaping_view}}
}

func givesByConversion(pile: *Pile)
    where ends pile.all
{
    let whole = Memory.new!{Derived}()
    pile.all.add(whole)     // swc-expected-error {{strict_err_escaping_view}}
}

func givesOneOfTwo(pile: *Pile, isLarge: bool)
    where ends pile.all
{
    let whole = Memory.new!{Derived}()
    let plain = Memory.new!{Base}()
    pile.all.add(isLarge ? ref whole.base : plain)     // swc-expected-error {{strict_err_escaping_view}}
}

func setsAPart(pile: *Pile)
    where ends pile.one
    where drops Base
{
    if let one = pile.one
    {
        Memory.delete(one)
    }

    let whole = Memory.new!{Derived}()
    pile.one = ref whole.base     // swc-expected-error {{strict_err_escaping_view}}
}

func deletesTheStart()
{
    let whole = Memory.new!{Derived}()
    Memory.delete(ref whole.base)     // swc-expected-error {{strict_err_escaping_view}}
}

func deletesTheMiddle()
{
    let whole = Memory.new!{Two}()
    Memory.delete(ref whole.second)     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: whole objects.
func givesWhole(pile: *Pile)
    where ends pile.all
{
    pile.all.add(Memory.new!{Base}())
}

func deletesWhole()
{
    let whole = Memory.new!{Derived}()
    Memory.delete(whole)
}

interface IText
{
    mtd const size()->u64,

    mtd release()
        where ends me
        where drops IText,
}

struct Leaf
{
    count: u64
}

impl IText for Leaf
{
    mtd const impl size()->u64 => .count

    mtd impl release()
        where ends me
        where drops IText
    {
        Memory.delete(me)
    }
}

struct First
{
    using leaf: Leaf
    id:         u64
}

struct Later
{
    id:   u64
    leaf: Leaf
}

struct Keeper
{
    #[Swag.Owns]
    text: maybe IText
}

impl Keeper
{
    mtd opDrop()
        where ends .text
        where drops IText
    {
        if let text = .text
        {
            text.release()
        }
    }
}

// The method releases a `Leaf`, wherever it is.
func releasesTheStart()
{
    let whole = Memory.new!{First}()
    let text: IText = ref whole.leaf
    text.release()     // swc-expected-error {{strict_err_escaping_view}}
}

func releasesTheMiddle()
{
    let whole = Memory.new!{Later}()
    let text: IText = ref whole.leaf
    text.release()     // swc-expected-error {{strict_err_escaping_view}}
}

func keepsTheStart(keeper: *Keeper)
    where ends keeper.text
    where drops IText
{
    if let text = keeper.text
    {
        text.release()
    }

    let whole = Memory.new!{First}()
    keeper.text = ref whole.leaf     // swc-expected-error {{strict_err_escaping_view}}
}

// Right
func releasesWhole()
{
    let leaf = Memory.new!{Leaf}()
    let text: IText = leaf
    text.release()
}

func deletesAnElement()
{
    var list: Array!{Base}
    list.add(Base{1})
    Memory.delete(ref list[0])     // swc-expected-error {{strict_err_escaping_view}}
}

func deletesGivenPart(whole: *Derived)
    where ends whole
    where drops Base
{
    Memory.delete(ref whole.base)     // swc-expected-error {{strict_err_escaping_view}}
}
