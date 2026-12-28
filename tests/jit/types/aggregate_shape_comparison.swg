#global private

struct AggregateShapeLeft
{
    a: s32
    b: s32
    c: s32
    d: s32
    e: s32
    f: s32
    g: s32
    h: s32
    i: s32
}

struct AggregateShapeSameOrder
{
    a: s32
    b: s32
    c: s32
    d: s32
    e: s32
    f: s32
    g: s32
    h: s32
    i: s32
}

alias AggregateShapeTuple = struct {a: s32, b: s32, c: s32, d: s32, e: s32, f: s32, g: s32, h: s32, i: s32}

#test
{
    let left = AggregateShapeLeft{a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9}
    let same = AggregateShapeSameOrder{a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9}
    let tuple:     AggregateShapeTuple = {a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9}
    var anonymous: struct
    {
        a: s32
        b: s32
        c: s32
        d: s32
        e: s32
        f: s32
        g: s32
        h: s32
        i: s32
    }
    let casted      = cast(AggregateShapeSameOrder, anonymous)
    let castedTuple = cast(AggregateShapeSameOrder, tuple)

    Swag.require(left == same)
    Swag.require(casted == AggregateShapeSameOrder{})
    Swag.require(castedTuple == same)
}
