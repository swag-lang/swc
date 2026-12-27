#global #[Swag.StrictSafety]
#global private
using Core

// Trusted code can make an object of the bytes of a block. The clause says where it is, although the type of the block says nothing of it.

struct Item
{
    value: u32
}

struct Room
{
    bytes: Array!{u8}
    other: Array!{u8}
    private hidden: Array!{u64}
}

struct Node
{
    #[Swag.View]
    room:  maybe *Room
    value: u32
}

impl Room
{
    #[Swag.Trusted("the block has an item at its start")]
    mtd at()->*Item
        where result from .bytes => cast(*Item, cast(*void, .bytes.toSlice().buffer))

    #[Swag.Trusted("the block has an item at its start")]
    mtd atHidden()->*Item
        where result from .hidden => cast(*Item, cast(*void, .hidden.toSlice().buffer))

    #[Swag.Trusted("the block has an item at its start")]
    mtd inside()->*Item
        where result from me => cast(*Item, cast(*void, .bytes.toSlice().buffer))

    #[Swag.Trusted("the block has a node at its start")]
    mtd node()->*Node
        where result from .bytes => cast(*Node, cast(*void, .bytes.toSlice().buffer))
}

func readsItem(room: *Room)->u32
    where ends room.bytes
{
    let item = room.at()
    room.bytes = {}
    return item.value     // swc-expected-error {{strict_err_ended_view}}
}

func readsHidden(room: *Room)->u32
    where ends room.hidden
{
    let item = room.atHidden()
    room.hidden = {}
    return item.value     // swc-expected-error {{strict_err_ended_view}}
}

func readsInside(room: *Room)->u32
    where ends room.bytes
{
    let item = room.inside()
    room.bytes = {}
    return item.value     // swc-expected-error {{strict_err_ended_view}}
}

func readsNode(room: *Room)->u32
    where ends room.bytes
{
    let node = room.node()
    room.bytes = {}
    return node.value     // swc-expected-error {{strict_err_ended_view}}
}

func empties(room: *Room)
    where ends any Room.bytes
{
    room.bytes = {}
}

func readsAfterAny(room: *Room)->u32
    where ends any Room.bytes
{
    let item = room.at()
    empties(room)
    return item.value     // swc-expected-error {{strict_err_ended_view}}
}

// Right: another block ends.
func readsBeside(room: *Room)->u32
    where ends room.other
{
    let item = room.at()
    room.other = {}
    return item.value
}

// Right: the value is read before.
func readsBefore(room: *Room)->u32
    where ends room.bytes
{
    let value = room.at().value
    room.bytes = {}
    return value
}
