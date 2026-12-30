#global #[Swag.StrictSafety]
#global private
using Core

// A clause 'me keeps x' of a method of an interface does not say in which field of the object the view goes. It goes in the fields that can
// show what another owns, as the ones that the type of the object has: not in an owner, whose end would then end what the view shows.

struct Request
{
    data:  maybe *void
    width: s32
}

interface ISink
{
    mtd open(request: Request)
        where me keeps request

    mtd take(value: *s32)
        where me keeps value

    mtd close()
        where ends me
}

struct Sink
{
    #[Swag.View]
    last: maybe *s32
    #[Swag.Owns]
    block: maybe *u8
}

impl Sink
{
    mtd opDrop() {}
}

impl ISink for Sink
{
    mtd impl open(_: Request) {}
    mtd impl take(_: *s32) {}
    mtd impl close() {}
}

// Right: the value is not in the block that the object owns, so that the end of the object leaves it.
func readAfterClose()->s32
{
    var value: s32
    var sink:  Sink
    let self: ISink = ref sink
    self.take(ref value)
    self.close()
    return value
}

// Right: the same for what a value shows. The value itself is a copy, which no view can show.
func requestAfterClose()
{
    var sink: Sink
    let self: ISink = ref sink
    var request: Request
    self.open(request)
    self.close()
    discard request.data
}

// Right: a literal ends with the call, and it shows nothing.
func openTwice()
{
    var sink: Sink
    let self: ISink = ref sink
    self.open({width: 96})
    self.close()
    self.open({width: 96})
    self.close()
}

// The receiver still shows the value, so that it cannot outlive it.
func keptPastItsValue()
{
    var sink: Sink
    let self: ISink = ref sink
    if true
    {
        var value: s32
        self.take(ref value)
    }

    self.close()     // swc-expected-error {{strict_err_ended_view}}
}

struct Lists
{
    items: Array!{u32}
}

struct Log
{
    seen: Array!{*u32}
}

interface ILog
{
    mtd note(value: *u32)
        where me keeps value
}

impl ILog for Log
{
    mtd impl note(_: *u32) {}
}

// The list of the object keeps the view, and the end of what it shows ends it.
func noteThenClear(lists: *Lists, log: *Log)
    where ends lists.items
    where log keeps lists.items
{
    let note: ILog = log
    note.note(ref lists.items[0])
    lists.items.clear()
    discard deref log.seen[0]     // swc-expected-error {{strict_err_ended_view}}
}

// The same for a receiver that the function makes.
func noteLocal(lists: *Lists)
    where ends lists.items
{
    var log: Log
    let note: ILog = ref log
    note.note(ref lists.items[0])
    lists.items.clear()
    discard deref log.seen[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Nothing tells in which of two objects of different types the view goes: each one is taken to show it.
struct Other
{
    #[Swag.View]
    first: maybe *s32
    #[Swag.View]
    second: maybe *s32
}

impl ISink for Other
{
    mtd impl open(_: Request) {}
    mtd impl take(_: *s32) {}
    mtd impl close() {}
}

func oneOfTwo(flag: bool)
{
    var sink:  Sink
    var other: Other
    var self:  ISink = ref sink
    if flag
    {
        self = ref other
    }

    if true
    {
        var value: s32
        self.take(ref value)
    }

    self.close()     // swc-expected-error {{strict_err_ended_view}}
}
