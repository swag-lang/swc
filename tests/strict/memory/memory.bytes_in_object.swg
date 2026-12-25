#global #[Swag.StrictSafety]
#global private

using Core

// The bytes of numbers leave a function in an object: the caller finds no bytes in what the clause names, so that the function is refused, as when
// it gives the bytes themselves.

struct List
{
    items: Array!{u64}
}

struct Note
{
    #[Swag.View]
    text: maybe [..] const u8
}

struct Desk
{
    #[Swag.View]
    last: maybe *Note
}

internal func alone(list: *List)->[..] const u8
{
    return cast([..] const u8, list.items.toSlice())     // swc-expected-error {{strict_err_untrusted_operation}}
}

internal func inAValue(list: *List)->Note
{
    var note: Note
    note.text = cast([..] const u8, list.items.toSlice())
    return note     // swc-expected-error {{strict_err_untrusted_operation}}
}

internal func inAMadeObject(list: *List)->*Note
{
    let note = Memory.new!{Note}()
    note.text = cast([..] const u8, list.items.toSlice())
    return note     // swc-expected-error {{strict_err_untrusted_operation}}
}

internal func behindAParameter(desk: *Desk, list: *List)
    where desk.last keeps list
{
    let note = Memory.new!{Note}()
    note.text = cast([..] const u8, list.items.toSlice())
    desk.last = note     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: the clause names the view of the numbers, so that the caller ties the object to them.
internal func ofAView(desk: *Desk, numbers: [..] const u64)
    where desk.last keeps numbers
{
    let note = Memory.new!{Note}()
    note.text = cast([..] const u8, numbers)
    desk.last = note
}

// Right: these are true bytes.
internal func ofBytes(desk: *Desk, bytes: *Array!{u8})
    where desk.last keeps bytes
{
    let note = Memory.new!{Note}()
    note.text = bytes.toSlice()
    desk.last = note
}

func readsTheNumbers()->u64
{
    var desk: Desk
    if true
    {
        var list: List
        ofAView(ref desk, list.items.toSlice())
    }

    let note = desk.last
    let text = note ? note.text : null     // swc-expected-error {{strict_err_ended_view}}
    return text ? text.count : 0
}
