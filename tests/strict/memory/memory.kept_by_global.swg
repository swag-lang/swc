#global #[Swag.StrictSafety]
#global private
using Core

// An object of the heap goes where others can reach it, and its storage ends from there while the function still has a view of it. A call has to
// come after the store: before it, nobody can find the object.

struct Leaf
{
    items: Array!{u64}
}

tls var g_Leaf: maybe *Leaf = null

internal func byTheVariable()->u64
{
    let leaf = Memory.new!{Leaf}()
    leaf.items.add(1)
    g_Leaf = leaf
    if leaf.items.count == 0
    {
        return 0
    }

    let first = ref leaf.items[0]
    let same  = g_Leaf
    if same
    {
        same.items.clear()
    }

    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

// The list of a hidden field, which a function of the module ends without a clause.
struct Box
{
    private items: Array!{u64}
}

impl Box
{
    internal mtd reset()
    {
        .items.clear()
    }
}

tls var g_Box: maybe *Box = null

func resetGlobal()
{
    let box = g_Box
    if box
    {
        box.reset()
    }
}

internal func byAFunction()->u64
{
    let box = Memory.new!{Box}()
    g_Box = box
    box.items.add(1)
    if box.items.count == 0
    {
        return 0
    }

    let first = ref box.items[0]
    resetGlobal()
    return deref first     // swc-expected-error {{strict_err_ended_view}}
}

// A public type, whose list no function ends without a clause.
public struct Room
{
    public items: Array!{u64}
    #[Swag.View]
    public next: maybe *Room
}

tls var g_Room: maybe *Room = null

internal func copyRoom(room: *Room)
    where room keeps g_Room
    where never locks
{
    room.next = g_Room
}

internal func byACopy(holder: *Room)->u64
    where holder keeps g_Room
    where ends any Room.items
{
    let room = Memory.new!{Room}()
    g_Room = room
    copyRoom(holder)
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

// This one can let another task of the thread run, which can end what the variable shows.
internal func copyAndWait(room: *Room)
    where room keeps g_Room
{
    room.next = g_Room
}

internal func afterAnotherTask()->u64
{
    var holder: Room
    copyAndWait(ref holder)
    let other = holder.next     // swc-expected-error {{strict_err_ended_view}}
    return other ? other.items.count : 0
}

internal func inALoop(holder: *Room, count: u64)->u64
    where holder keeps g_Room
    where ends any Room.items
{
    let room = Memory.new!{Room}()
    if room.items.count == 0
    {
        return 0
    }

    let first = ref room.items[0]
    var sum: u64
    for count
    {
        let other = holder.next
        if other
        {
            other.items.clear()
        }

        sum += deref first     // swc-expected-error {{strict_err_ended_view}}
        copyRoom(holder)
        g_Room = room
    }

    return sum
}

// Right: no call can have copied the address of the new object before the end.
internal func byAnotherPlace(holder: *Room)->u64
    where ends any Room.items
{
    let room = Memory.new!{Room}()
    g_Room = room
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

    return deref first
}

// Right: these objects are others.
internal func byOtherObjects(given: *Room)->u64
    where ends given.items
{
    let room = Memory.new!{Room}()
    let next = Memory.new!{Room}()
    var mine: Room
    g_Room = room
    copyRoom(ref mine)
    if room.items.count == 0
    {
        return 0
    }

    let first = ref room.items[0]
    mine.items.clear()
    next.items.clear()
    given.items.clear()
    return deref first
}

// Right: the call comes before the store.
internal func beforeTheStore()->u64
{
    let box = Memory.new!{Box}()
    box.items.add(1)
    if box.items.count == 0
    {
        return 0
    }

    let first = ref box.items[0]
    resetGlobal()
    let result = deref first
    g_Box = box
    return result
}
