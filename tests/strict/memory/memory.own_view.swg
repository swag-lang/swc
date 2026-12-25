#global #[Swag.StrictSafety]
#global public
using Core

// An object has a view of a part of itself, and a function ends this part. The function leaves no view that ended in the fields of the
// object, at each way out and before a call that can reach it. So its callers read the object after it.

struct Cursor
{
    bytes: Array!{u8}

    #[Swag.View]
    place: maybe *u8
}

func check(value: u8) fail
{
    if value == 0
    {
        fail Swag.BaseError{"zero"}
    }
}

func run(callback: func||()) { callback(); }

impl Cursor
{
    // Right: this source alone can do it.
    mtd start()
    {
        .place = ref .bytes[0]
    }

    // Right: the view gets a new value before the end.
    mtd grow()
        where ends .bytes
    {
        .bytes.add(1_u8)
        .place = null
    }

    // Right: the view leaves first.
    mtd leavesFirst()
        where ends .bytes
    {
        .place = null
        .bytes.add(1_u8)
    }

    // Wrong: the field still shows the old block at the end.
    mtd growsAndLeaves()
        where ends .bytes
    {
        .bytes.add(1_u8)     // swc-expected-error {{strict_err_ended_view}}
    }

    // Wrong: the way out by an error leaves the field as it was.
    mtd growsAndFails(value: u8) fail
        where ends .bytes
    {
        .bytes.add(value)     // swc-expected-error {{strict_err_ended_view}}
        try check(value)
        .place = null
    }

    // Right: a 'defer' runs at each way out.
    mtd growsAndDefers(value: u8) fail
        where ends .bytes
    {
        defer .place = null
        .bytes.add(value)
        try check(value)
    }

    // Wrong: only one path gives the field a new value.
    mtd growsOnOnePath(value: u8)
        where ends .bytes
    {
        .bytes.add(value)     // swc-expected-error {{strict_err_ended_view}}
        if value != 0
        {
            .place = null
        }
    }

    // Wrong: the callback can read the object before its field is renewed.
    mtd growsAndCalls(callback: func||())
        where ends .bytes
    {
        .bytes.add(1_u8)     // swc-expected-error {{strict_err_ended_view}}
        callback()
        .place = null
    }

    // Wrong: another function runs the callback.
    mtd growsAndHands(callback: func||())
        where ends .bytes
    {
        .bytes.add(1_u8)     // swc-expected-error {{strict_err_ended_view}}
        run(callback)
        .place = null
    }

    // Right: the callback is one of this function, and reads nothing of the object.
    mtd growsAndRuns()
        where ends .bytes
    {
        .bytes.add(1_u8)
        run(func||() {})
        .place = null
    }
}

// Wrong: a function that is not a method has the same duty.
func growsOutside(cursor: *Cursor)
    where ends cursor.bytes
{
    cursor.bytes.add(1_u8)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: 'grow' leaves no view that ended in the object.
func reads(cursor: *Cursor)->u8
    where ends cursor.bytes
{
    cursor.grow()
    return cursor.place ? deref cursor.place : 0
}

// Wrong: a view that the caller has beside the object is not renewed.
func readsItsOwn(cursor: *Cursor)->u8
    where ends cursor.bytes
{
    let place = cursor.place
    cursor.grow()
    return place ? deref place : 0     // swc-expected-error {{strict_err_ended_view}}
}

enum HolderKind { None, List, Text }

union HolderValue(HolderKind)
{
    case .List:
    list: Array!{u8}
    case .Text:
    text: string
}

struct Holder
{
    value: HolderValue = .None
}

// Right: the text and the list are never there together.
func addsToTheCase(holder: *Holder)
    where ends holder.value
{
    if holder.value is .List
    {
        holder.value.list.add(1_u8)
    }
}
