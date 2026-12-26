#global #[Swag.StrictSafety]
#global private
using Core

// A private function without clause stores or gives the bytes of the numbers that a list owns, and other private functions, or a closure, call it.
// The end of the list ends these bytes for each caller.

struct Keeper
{
    #[Swag.View]
    bytes: maybe [..] const u8
    #[Swag.View]
    other: maybe [..] const u8
}

struct Pair
{
    left:  Array!{u64}
    right: Array!{u8}
    one:   u64
}

func numbersOf(list: *Array!{u64})->[..] const u64
    where result from list => list.toSlice()

func bytesOf(list: *Array!{u8})->[..] const u8
    where result from list => list.toSlice()

func keep(keeper: *Keeper, list: *Array!{u64})
{
    keeper.bytes = cast([..] const u8, numbersOf(list))
}

func keep2(keeper: *Keeper, list: *Array!{u64})
{
    keep(keeper, list)
}

func keep3(keeper: *Keeper, list: *Array!{u64})
{
    keep2(keeper, list)
}

func keepOther(keeper: *Keeper, list: *Array!{u64})
{
    var mine: Keeper
    keep(ref mine, list)
    keeper.other = mine.bytes
}

func keepOne(keeper: *Keeper, pair: *Pair, isLeft: bool)
{
    if isLeft
    {
        keep(keeper, ref pair.left)
    }
    else
    {
        keeper.bytes = bytesOf(ref pair.right)
    }
}

func keepOneByCall(keeper: *Keeper, pair: *Pair)
{
    keepOne(keeper, pair, true)
}

func give(list: *Array!{u64})->[..] const u8  => cast([..] const u8, numbersOf(list))
func give2(list: *Array!{u64})->[..] const u8 => give(list)
func give3(list: *Array!{u64})->[..] const u8 => give2(list)
func keepGiven(keeper: *Keeper, list: *Array!{u64})
{
    keeper.bytes = give2(list)
}

func keepGiven2(keeper: *Keeper, list: *Array!{u64})
{
    keepGiven(keeper, list)
}

func size(bytes: maybe [..] const u8)->u64 => bytes ? bytes.count : 0

func afterThreeCalls()->u64
{
    var list:   Array!{u64}
    var keeper: Keeper
    keep3(ref keeper, ref list)
    list.clear()
    return size(keeper.bytes)     // swc-expected-error {{strict_err_ended_view}}
}

func byAnotherKeeper()->u64
{
    var list:   Array!{u64}
    var keeper: Keeper
    keepOther(ref keeper, ref list)
    list.clear()
    return size(keeper.other)     // swc-expected-error {{strict_err_ended_view}}
}

func numbersOrBytes()->u64
{
    var pair:   Pair
    var keeper: Keeper
    keepOneByCall(ref keeper, ref pair)
    pair.left.clear()
    return size(keeper.bytes)     // swc-expected-error {{strict_err_ended_view}}
}

func bytesOrNumbers()->u64
{
    var pair:   Pair
    var keeper: Keeper
    keepOneByCall(ref keeper, ref pair)
    pair.right.clear()
    return size(keeper.bytes)     // swc-expected-error {{strict_err_ended_view}}
}

func givenByCalls()->u64
{
    var list: Array!{u64}
    let bytes = give3(ref list)
    list.clear()
    return size(bytes)     // swc-expected-error {{strict_err_ended_view}}
}

func keptAndGiven()->u64
{
    var list:   Array!{u64}
    var keeper: Keeper
    keepGiven2(ref keeper, ref list)
    list.clear()
    return size(keeper.bytes)     // swc-expected-error {{strict_err_ended_view}}
}

func endOfScope()->u64
{
    var keeper: Keeper
    if true
    {
        var list: Array!{u64}
        keep3(ref keeper, ref list)
    }

    return size(keeper.bytes)     // swc-expected-error {{strict_err_ended_view}}
}

func byAClosure()->u64
{
    var list:   Array!{u64}
    var keeper: Keeper
    let run = func|ref keeper, ref list|() { keep2(ref keeper, ref list); }
    run()
    list.clear()
    return size(keeper.bytes)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: another list ends.
func right()->u64
{
    var list, other: Array!{u64}
    var keeper:      Keeper
    keep3(ref keeper, ref list)
    other.clear()
    return size(keeper.bytes)
}
