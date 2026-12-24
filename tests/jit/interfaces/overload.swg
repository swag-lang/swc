#global private

interface IOverloaded
{
    mtd select(value: string)->s32
    mtd select(value: *s32)->s32
    mtd select(value: Selection)->s32
}

struct Selection
{
    value: s32
}

struct Overloaded {}

impl IOverloaded for Overloaded
{
    mtd impl select(_: string)->s32
    {
        return 1
    }

    mtd impl select(_: *s32)->s32
    {
        return 2
    }

    mtd impl select(value: Selection)->s32
    {
        return value.value
    }
}

#test
{
    var object: Overloaded
    let renderer = cast(IOverloaded, ref object)
    var value:  s32

    Swag.require(renderer.select("value") == 1)
    Swag.require(renderer.select(ref value) == 2)
    Swag.require(renderer.select(Selection{3}) == 3)
}
