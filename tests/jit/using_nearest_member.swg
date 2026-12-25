#global private

// The member that crosses the fewest 'using' fields is the one of the struct, whatever their order.

struct NearFar
{
    value: s32
}

struct NearMiddle
{
    using far: NearFar
}

struct NearClose
{
    value: s32
}

impl NearFar
{
    const Kind = 1
    mtd const kind()->s32 => 1
}

impl NearClose
{
    const Kind = 2
    mtd const kind()->s32 => 2
}

struct NearBoth
{
    using middle: NearMiddle
    using close:  NearClose
}

#test
{
    var item: NearBoth
    item.middle.far.value = 3
    item.close.value      = 4
    Swag.require(item.value == 4)
    Swag.require(item.kind() == 2)
    Swag.require(NearBoth.Kind == 2)
}
