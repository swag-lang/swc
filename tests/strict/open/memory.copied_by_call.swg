#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a function without clause puts in a variable of its caller the address that a variable of the program has, and the
// caller does not know that this is the object that it made. The same with a parameter in place of the variable is refused
// (`memory.kept_by_global.swg`).

public struct Room
{
    public items: Array!{u64}
    #[Swag.View]
    public next: maybe *Room
}

tls var g_Room: maybe *Room = null

internal func copyRoom(room: *Room)
{
    room.next = g_Room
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
