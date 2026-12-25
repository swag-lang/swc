#global #[Swag.StrictSafety]
#global private

using Core

// The bytes of a text that a call found: these are bytes for the caller too.

struct Names
{
    #[Swag.View]
    items: Array!{string}
}

struct Note
{
    #[Swag.View]
    text: maybe [..] const u8
}

internal func nameOf(names: *const Names)->string
    where result from names => names.items.count != 0 ? names.items[0] : ""

internal func noteOf(names: *const Names)->Note
    where result from names
{
    var note: Note
    note.text = cast([..] const u8, nameOf(names))
    return note
}

internal func madeOf(names: *const Names)->*Note
    where result from names
{
    let note = Memory.new!{Note}()
    note.text = cast([..] const u8, nameOf(names))
    return note
}

// The same when a call puts the text in the object.
internal func fill(note: *Note, names: *const Names)
    where note keeps names
{
    note.text = cast([..] const u8, nameOf(names))
}

internal func filledOf(names: *const Names)->*Note
    where result from names
{
    let note = Memory.new!{Note}()
    fill(note, names)
    return note
}

// The same with what a call gave.
internal func againOf(names: *const Names)->Note
    where result from names => noteOf(names)

internal func madeAgainOf(names: *const Names)->*Note
    where result from names => madeOf(names)

internal func keepOf(note: *Note, names: *const Names)
    where note keeps names
{
    deref note = noteOf(names)
}

struct Named
{
    kind: u64
    name: string = ""
}

struct Reader
{
    #[Swag.View]
    names: *const Names
}

func namedOf(reader: *const Reader, isFirst: bool)->Named
{
    if not isFirst
    {
        return {}
    }

    return {1, nameOf(reader.names)}
}

internal func namedAt(reader: *const Reader)->Named
    where result from reader.names
{
    return {1, nameOf(reader.names)}
}
