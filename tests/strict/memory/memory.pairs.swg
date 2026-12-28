#global #[Swag.StrictSafety]
#global private
using Core

// Right: a value of several addresses is written at once in the place that the clause names.

struct Two
{
    #[Swag.View]
    left: *u32
    #[Swag.View]
    right: *u32
}

struct Kept
{
    #[Swag.View]
    pair: struct {left: *u32, right: *u32}
    two:  Two
    #[Swag.View]
    one: struct {left: *u32, right: u32}
}

public func a(list: *Array!{u32}, kept: *Kept)
    where kept keeps list
{
    kept.two = {ref list[0], ref list[1]}
}

public func b(list: *Array!{u32}, kept: *Kept)
    where kept keeps list
{
    kept.one = {ref list[0], 1}
}

public func c(list: *Array!{u32}, kept: *Kept)
    where kept keeps list
{
    let pair = {left: ref list[0], right: ref list[1]}
    kept.pair = pair
}

public func d(list: *Array!{u32}, kept: *Kept)
    where kept keeps list
{
    kept.pair.left  = ref list[0]
    kept.pair.right = ref list[1]
}
