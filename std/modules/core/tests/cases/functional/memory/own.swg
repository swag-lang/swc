#global private

var g_OwnTestDrops = 0

struct OwnTestBase
{
    value: s32
}

struct OwnTestWhole
{
    using base: OwnTestBase
    name:       String
}

impl OwnTestWhole
{
    mtd opDrop()
    {
        g_OwnTestDrops += 1
    }
}

// The object ends with its owner, once, at an address that a move does not change.
#test
{
    g_OwnTestDrops = 0
    scope
    {
        var first   = Own!{OwnTestWhole}.create(OwnTestWhole{base: {value: 5}, name: "one"})
        let address = first.get()
        var second  = #move first
        Swag.require(first.isEmpty() and not second.isEmpty())
        Swag.require(second.get() == address and second.get().name == "one")
        second.getMutable().value = 6
        Swag.require(second.get().value == 6)
        g_OwnTestDrops = 0
    }

    Swag.require(g_OwnTestDrops == 1)
}

// The whole object ends, even when the owner only knows how it starts.
#test
{
    g_OwnTestDrops = 0
    var owners: Array!{Own!{OwnTestBase}}
    for i in 20
    {
        owners.add(Own!{OwnTestBase}.create(OwnTestWhole{base: {value: cast(s32, i)}, name: Format.toString("name %", i)}))
    }

    for ref owner, i in owners
    {
        Swag.require(owner.get().value == cast(s32, i))
    }

    g_OwnTestDrops = 0
    owners.removeAt(3)
    Swag.require(g_OwnTestDrops == 1)
    owners.clear()
    Swag.require(g_OwnTestDrops == 20)
}
