#global #[Swag.StrictSafety]
#global private
using Core

// A function puts in a place of its caller the address that a variable of the program has. Its signature says it, so that the caller knows that a
// later call can end what this place shows, and that it can be an object that the caller has another view of.

public struct Room
{
    public items: Array!{u64}
    #[Swag.View]
    public next: maybe *Room
}

public struct House
{
    #[Swag.View]
    public main: maybe *Room
    public last: Room
}

tls var g_Room:  maybe *Room = null
tls var g_Other: maybe *Room = null

const Names = ["a", "b"]

public struct Label
{
    #[Swag.View]
    public name: maybe string
}

internal func copyUnsaid(room: *Room)
{
    room.next = g_Room     // swc-expected-error {{strict_err_missing_clause}}
}

internal func copyOther(room: *Room)
    where room.next keeps g_Other
{
    room.next = g_Room     // swc-expected-error {{strict_err_missing_clause}}
}

internal func copyElsewhere(house: *House)
    where house.main keeps g_Room
{
    house.last.next = g_Room     // swc-expected-error {{strict_err_missing_clause}}
}

internal func copyByAName(room: *Room)
{
    let mine = g_Room
    if mine
    {
        room.next = mine     // swc-expected-error {{strict_err_missing_clause}}
    }
}

internal func copyRoom(room: *Room)
    where room keeps g_Room
    where never locks
{
    room.next = g_Room
}

internal func copyInWhole(room: *Room)
    where room keeps g_Room
    where never locks
{
    room.next = g_Room
}

func copyPrivate(room: *Room)
{
    room.next = g_Room
}

// Right: nothing ends a constant.
internal func nameIt(label: *Label)
{
    label.name = Names[1]
}

// Right: a variable of the function, and another one of the program.
internal func copyHere()
{
    var room: Room
    room.next = g_Room
    g_Other   = g_Room
}

internal func byACopy()->u64
    where ends any Room.items
{
    var holder: Room
    let room = Memory.new!{Room}()
    g_Room = room
    copyRoom(ref holder)
    if room.items.count == 0
    {
        return 0
    }

    let first = ref room.items[0]
    let other = holder.next
    if other
    {
        other.items.clear()
    }

    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

internal func byAPrivateOne()->u64
    where ends any Room.items
{
    var holder: Room
    let room = Memory.new!{Room}()
    g_Room = room
    copyPrivate(ref holder)
    if room.items.count == 0
    {
        return 0
    }

    let first = ref room.items[0]
    let other = holder.next
    if other
    {
        other.items.clear()
    }

    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

internal func byAParameter(room: *Room)->u64
    where ends any Room.items
{
    var holder: Room
    copyInWhole(ref holder)
    if room.items.count == 0
    {
        return 0
    }

    let first = ref room.items[0]
    let other = holder.next
    if other
    {
        other.items.clear()
    }

    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the first view is not used after the end.
internal func inOrder()->u64
    where ends any Room.items
{
    var holder: Room
    let room = Memory.new!{Room}()
    g_Room = room
    copyRoom(ref holder)
    let count = room.items.count
    let other = holder.next
    if other
    {
        other.items.clear()
    }

    return count
}
