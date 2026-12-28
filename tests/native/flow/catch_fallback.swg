#global private

// 'catch e orelse V' evaluates V only when e fails and converts it to the result type.
// V can read the error that 'as e' names for this failure.

struct FallbackError
{
    using base: Swag.BaseError
    code:       s32 = 0
}

struct FallbackPoint
{
    x: s32 = 5
    y: s32 = 7
}

struct FallbackItem
{
    value: s32
}

var g_fallbackItem  = FallbackItem{value: 3}
var g_fallbackOther = FallbackItem{value: 9}
var g_fallbackEvals = 0

func fallbackCount(ok: bool)->s32 fail
{
    if not ok
    {
        fail FallbackError{base: Swag.BaseError{"no count"}, code: 11}
    }
    return 4
}

func fallbackPoint(ok: bool)->FallbackPoint fail
{
    if not ok
    {
        fail FallbackError{base: Swag.BaseError{"no point"}, code: 12}
    }
    return {x: 1, y: 2}
}

func fallbackItem(ok: bool)->*FallbackItem fail
{
    if not ok
    {
        fail FallbackError{base: Swag.BaseError{"no item"}, code: 13}
    }
    return ref g_fallbackItem
}

func fallbackTuple(ok: bool)->struct {value: s32, valid: bool} fail
{
    if not ok
    {
        fail FallbackError{base: Swag.BaseError{"no tuple"}, code: 14}
    }
    return {value: 8, valid: true}
}

func fallbackValue(value: s32)->s32
{
    g_fallbackEvals += 1
    return value
}

func fallbackCode(err: maybe any)->s32 => err == null ? 0 : assume cast(FallbackError, err).code

#test
{
    g_fallbackEvals = 0
    Swag.require((catch fallbackCount(true) orelse fallbackValue(-1)) == 4)
    Swag.require(g_fallbackEvals == 0)
    Swag.require((catch fallbackCount(false) orelse fallbackValue(-1)) == -1)
    Swag.require(g_fallbackEvals == 1)
}

// The fallback reads the capture bound by the same handler.
#test
{
    let value = catch fallbackCount(false) as e orelse fallbackCode(e)
    Swag.require(value == 11)

    let other = catch fallbackCount(true) as e orelse fallbackCode(e)
    Swag.require(other == 4)
}

// Aggregate fallback construction uses the initializer written in the source.
#test
{
    let point = catch fallbackPoint(false) orelse FallbackPoint{}
    Swag.require(point.x == 5 and point.y == 7)

    let explicit = catch fallbackPoint(false) orelse {x: -1, y: -2}
    Swag.require(explicit.x == -1 and explicit.y == -2)

    let success = catch fallbackPoint(true) orelse FallbackPoint{}
    Swag.require(success.x == 1 and success.y == 2)

    let pair = catch fallbackTuple(false) orelse {value: -1, valid: false}
    Swag.require(pair.value == -1 and not pair.valid)
}

// 'orelse' supplies a non-null pointer on failure.
#test
{
    let item = catch fallbackItem(false) orelse ref g_fallbackOther
    Swag.require(item.value == 9)

    let found = catch fallbackItem(true) orelse ref g_fallbackOther
    Swag.require(found.value == 3)
}

// A fallback may handle its own failure.
#test
{
    let value = catch fallbackCount(false) orelse catch fallbackCount(false) orelse 21
    Swag.require(value == 21)
}

func fallbackProduce!{T}(ok: bool, value: T)->T fail
{
    if not ok
    {
        fail FallbackError{base: Swag.BaseError{"no value"}, code: 15}
    }
    return value
}

func fallbackGeneric!{T}(ok: bool, value: T, fallback: T)->T => catch fallbackProduce(ok, value) orelse fallback

#test
{
    Swag.require(fallbackGeneric(true, 1, 2) == 1)
    Swag.require(fallbackGeneric(false, 1, 2) == 2)
    Swag.require(fallbackGeneric(false, 1.5, 2.5) == 2.5)
}

var g_fallbackDrops = 0

struct FallbackOwned
{
    id: s32
}

impl FallbackOwned
{
    mtd opDrop() { g_fallbackDrops += 1 }
    mtd opPostCopy() {}
}

func fallbackOwned(ok: bool)->FallbackOwned fail
{
    if not ok
    {
        fail FallbackError{base: Swag.BaseError{"no owned"}, code: 16}
    }
    return {id: 1}
}

// A temporary fallback is adopted by the result; a named one is copied, and both are dropped.
#test
{
    g_fallbackDrops = 0
    scope
    {
        let owned = catch fallbackOwned(false) orelse FallbackOwned{id: 2}
        Swag.require(owned.id == 2)
    }

    Swag.require(g_fallbackDrops == 1)

    g_fallbackDrops = 0
    scope
    {
        let named = FallbackOwned{id: 3}
        let owned = catch fallbackOwned(false) orelse named
        Swag.require(owned.id == 3)
    }

    Swag.require(g_fallbackDrops == 2)
}
