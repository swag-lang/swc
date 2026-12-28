#global #[Swag.StrictSafety]
#global private
using Core

// A type without a name is read as any struct is: what it has inside counts, and an object can start with one.

struct Starts
{
    pair: struct {left: u32, right: u32}
    text: String
}

struct Kept
{
    #[Swag.View]
    pair: struct {left: *u32, right: *u32}
}

public func sumOf(item: *const Starts)->u32 => item.pair.left + item.pair.right

func readBoth(pair: struct {left: *u32, right: *u32})->u32 => deref pair.left + deref pair.right

public func readAll(values: [..] u32)->u32
{
    var sum: u32
    for i in values.count - 1
    {
        sum += readBoth({ref values[i], ref values[i + 1]})
    }

    return sum
}

public func keepsPair(list: *Array!{u32}, kept: *Kept)
{
    kept.pair = {ref list[0], ref list[1]}     // swc-expected-error {{strict_err_missing_clause}}
}

public func keepsPairSaid(list: *Array!{u32}, kept: *Kept)
    where kept keeps list
{
    kept.pair = {ref list[0], ref list[1]}
}

public func keepsOne(list: *Array!{u32}, kept: *Kept)
    where kept keeps list
{
    kept.pair.left = ref list[0]
}

func readAfter()
{
    var list: Array!{u32}
    list.add(1)
    let pair = {left: ref list[0], right: 2}
    list.clear()
    discard deref pair.left     // swc-expected-error {{strict_err_ended_view}}
}
