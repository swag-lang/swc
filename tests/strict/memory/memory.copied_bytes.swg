#global #[Swag.StrictSafety]
#global private
using Core

// The bytes of numbers, once copied through a variable, an element or a call that keeps them, are still those of the numbers.

struct Leaf
{
    items: Array!{u64}
    count: u64
    grid:  [4] u64
}

struct Keeper
{
    #[Swag.View]
    bytes: [..] const u8
}

struct Two
{
    #[Swag.View]
    name: string
    #[Swag.View]
    bytes: [..] const u8
}

internal func copyInto(keeper: *Keeper, list: *Array!{u64})
    where keeper keeps list
{
    var local = Keeper{cast([..] const u8, list.toSlice())}
    deref keeper = local     // swc-expected-error {{strict_err_untrusted_operation}}
}

internal func copyOf(list: *Array!{u64})->Keeper
    where result from list
{
    var local = Keeper{cast([..] const u8, list.toSlice())}
    return local     // swc-expected-error {{strict_err_untrusted_operation}}
}

internal func addTo(keepers: *Array!{Two}, list: *Array!{u64})
    where keepers keeps list
    where ends keepers
{
    keepers.add(Two{"a", cast([..] const u8, list.toSlice())})     // swc-expected-error {{strict_err_untrusted_operation}}
}

internal func setIn(keepers: [..] Two, i: u64, list: *Array!{u64})
    where i < keepers.count
    where keepers keeps list
{
    keepers[i].bytes = cast([..] const u8, list.toSlice())     // swc-expected-error {{strict_err_untrusted_operation}}
}

internal func ofGrid(leaf: *Leaf)->[..] const u8
    where result from leaf.grid => cast([..] const u8, leaf.grid)     // swc-expected-error {{strict_err_untrusted_operation}}

internal func ofItems(leaf: *Leaf)->[..] const u8
    where result from leaf.items => cast([..] const u8, leaf.items.toSlice())     // swc-expected-error {{strict_err_untrusted_operation}}

// The callers of a function without clause read which place its body gives.
private func hiddenField(leaf: *Leaf)->*const u8     => cast(*const u8, ref leaf.count)
private func hiddenItems(leaf: *Leaf)->[..] const u8 => cast([..] const u8, leaf.items.toSlice())
private func hiddenGrid(leaf: *Leaf)->[..] const u8  => cast([..] const u8, leaf.grid)
private func hiddenKeep(keeper: *Keeper, leaf: *Leaf)
{
    keeper.bytes = cast([..] const u8, leaf.items.toSlice())
}

private func hiddenCopy(keeper: *Keeper, leaf: *Leaf)
{
    var local = Keeper{cast([..] const u8, leaf.items.toSlice())}
    deref keeper = local
}

func readField()->u8
{
    let first = 1_u8
    var bytes: *const u8 = ref first
    if true
    {
        var leaf: Leaf
        bytes = hiddenField(ref leaf)
    }

    return deref bytes     // swc-expected-error {{strict_err_ended_view}}
}

func readItems()->u8
{
    var leaf: Leaf
    leaf.items.add(4)
    let bytes = hiddenItems(ref leaf)
    leaf.items.clear()
    return bytes.count != 0 ? bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

func readGrid()->u8
{
    var bytes: [..] const u8 = "a"
    if true
    {
        var leaf: Leaf
        bytes = hiddenGrid(ref leaf)
    }

    return bytes.count != 0 ? bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

func readKept()->u8
{
    var leaf: Leaf
    var keeper = Keeper{"a"}
    hiddenKeep(ref keeper, ref leaf)
    leaf.items.clear()
    return keeper.bytes.count != 0 ? keeper.bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

func readCopy()->u8
{
    var leaf: Leaf
    var keeper = Keeper{"a"}
    hiddenCopy(ref keeper, ref leaf)
    leaf.items.clear()
    return keeper.bytes.count != 0 ? keeper.bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

struct Tree
{
    leaves: Array!{Leaf}
}

private func hiddenGridAgain(leaf: *Leaf)->[..] const u8 => hiddenGrid(leaf)
private func hiddenBehind(tree: *Tree)->[..] const u8    => tree.leaves.count != 0 ? hiddenItems(ref tree.leaves[0]) : "a"

func readGridAgain()->u8
{
    var bytes: [..] const u8 = "a"
    if true
    {
        var leaf: Leaf
        bytes = hiddenGridAgain(ref leaf)
    }

    return bytes.count != 0 ? bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

func readBehind()->u8
{
    var tree: Tree
    let bytes = hiddenBehind(ref tree)
    tree.leaves.clear()
    return bytes.count != 0 ? bytes[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the bytes are read before the numbers end.
func readInTime()->u8
{
    var leaf: Leaf
    let bytes = hiddenItems(ref leaf)
    let first = bytes.count != 0 ? bytes[0] : 0
    leaf.items.clear()
    return first
}
