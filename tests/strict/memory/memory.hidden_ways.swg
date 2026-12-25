#global #[Swag.StrictSafety]
#global public
using Core

// The ways to a hidden list that count: through several objects, by a text that can be any part of it, and in a list whose holder is shown.

struct Timer
{
    name: String
}

struct Hidden
{
    private items: Array!{Timer}
}

struct App
{
    private
    {
        hidden: Hidden
        title:  String
    }
}

struct Outer
{
    private list: Hidden
}

struct Two
{
    private
    {
        left:  Array!{Timer}
        right: Array!{Timer}
    }
}

impl Hidden
{
    mtd add(name: string)
    {
        .items.add(Timer{String.from(name)})
    }

    mtd count()->u64 => .items.count
}

impl App
{
    // Wrong: 'touch' adds to the list that an object of this one has.
    mtd holdsInAnObject()
        where .hidden.items.count != 0
    {
        let timer = ref .hidden.items[0]
        .touch()
        discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
    }

    mtd touch()
    {
        .hidden.add("a")
    }

    // Right: no function changes the title.
    mtd holdsTheTitle()->u64
    {
        let title = .title.toString()
        .touch()
        return title.count
    }

    // Wrong: the text can be the name of an item.
    mtd holdsAText()->u64
        where .hidden.items.count != 0
    {
        let text = .title.length ? .title.toString() : .hidden.items[0].name.toString()
        .touch()
        return text.count     // swc-expected-error {{strict_err_ended_view}}
    }

    // Right: an object of the function, which no other one knows.
    mtd holdsAnObjectOfItsOwn()->u64
    {
        var other = Hidden{}
        other.add("b")
        return other.count()
    }
}

impl Outer
{
    // This one shows the list, so that what 'Hidden' does to its items is still hidden, by the field of 'Hidden'.
    mtd inside()->*Hidden
        where result from me => ref .list

    mtd adds()
    {
        .list.add("c")
    }
}

func holdsAcrossTheOuter(outer: *Outer)
{
    let list = outer.inside()
    outer.adds()
    discard list.count()
}

impl Two
{
    mtd addsLeft()
    {
        .left.add(Timer{})
    }

    mtd addsRight()
        where ends .right
    {
        .right.add(Timer{})
    }

    // Right: only the other list grows.
    mtd holdsTheRight()
        where .right.count != 0
    {
        let timer = ref .right[0]
        .addsLeft()
        discard timer.name.length
    }

    // Wrong: the clause says that this one grows.
    mtd holdsTheRightToo()
        where .right.count != 0
        where ends .right
    {
        let timer = ref .right[0]
        .addsRight()
        discard timer.name.length     // swc-expected-error {{strict_err_ended_view}}
    }
}
