#global #[Swag.StrictSafety]
#global public
using Core

// `value keeps value` says that the views of an object change places. It gives the object no view of itself.

struct Pair
{
    #[Swag.View]
    first: [..] const u32 = []

    #[Swag.View]
    second: [..] const u32 = []

    id:    u32
    slots: [4] u32
}

func exchange(value: *Pair)
    where value keeps value
{
    let first = value.first
    value.first  = value.second
    value.second = first
}

// Right: the object has a number of the type that its views show, and none of its views can show it.
func exchangeTwice(value: *Pair)
{
    exchange(value)
    exchange(value)
}

// A view of the fields of the object itself is refused, with the clause too.
func showsItself(value: *Pair)
    where value keeps value
{
    value.first = value.slots[0 until 4]     // swc-expected-error {{strict_err_escaping_view}}
}

// What the views show still goes from one field to the other.
func useAfterExchange()
{
    var list: Array!{u32}
    list.add(1)
    var pair: Pair
    pair.first = list.toSlice()
    exchange(ref pair)
    list.add(2)
    discard pair.second.count     // swc-expected-error {{strict_err_ended_view}}
}

// And out of the function that has the storage.
func leaves(result: *Pair)
{
    var local: [4] u32
    var pair: Pair
    pair.first = local[0 until 4]
    exchange(ref pair)
    result.second = pair.second     // swc-expected-error {{strict_err_escaping_view}}
}

// An object that owns a block can show it: the call can have given it such a view, which ends with the block.
struct Buffer
{
    bytes: Array!{u8}

    #[Swag.View]
    cursor: [..] const u8 = []
}

func rewind(value: *Buffer)
    where value keeps value
{
    value.cursor = value.bytes.toSlice()
}

func useCursorAfterAdd()
{
    var buffer: Buffer
    buffer.bytes.add(1)
    rewind(ref buffer)
    buffer.bytes.add(2)
    discard buffer.cursor.count     // swc-expected-error {{strict_err_ended_view}}
}

// The same on the elements of a slice, as a sort that calls itself does.
struct Entry
{
    #[Swag.View]
    text: [..] const u32 = []

    id:   u32
}

func order(values: [..] Entry)
    where values keeps values
{
    discard values
}

func orderAgain(values: [..] Entry)
    where values keeps values
{
    order(values)
}
