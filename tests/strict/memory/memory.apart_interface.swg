#global #[Swag.StrictSafety]
#global public
using Core

// A method of an interface that says `me apart from cursor` can be called with a cursor that the clauses of the caller keep apart. The object of
// an interface has no type, so only these clauses, or the storage of the function alone, tell an argument apart from it.

struct Cursor
{
    bytes: Array!{u8}
}

interface ISink
{
    mtd take(cursor: *Cursor)
        where ends me
        where me apart from cursor

    mtd inner()->*Cursor
        where result from me
}

struct Sink
{
    cursor: Cursor
}

impl ISink for Sink
{
    mtd impl take(cursor: *Cursor)
    {
        discard cursor
    }

    mtd impl inner()->*Cursor => ref .cursor
}

// Right: the clause of the function says what the method asks for.
private func walk(cursor: *Cursor, sink: ISink)
    where ends sink
    where sink apart from cursor
{
    sink.take(cursor)
    sink.take(cursor)
}

// Right: a caller with the same clauses.
func outer(cursor: *Cursor, sink: ISink)
    where ends sink
    where sink apart from cursor
{
    walk(cursor, sink)
}

// Right: nothing else has the cursor of the function.
func alone(sink: ISink)
    where ends sink
{
    var cursor: Cursor
    sink.take(ref cursor)
}

// Wrong: nothing says that the sink does not have the cursor.
func unsaid(cursor: *Cursor, sink: ISink)
    where ends sink
{
    sink.take(cursor)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: what the sink gives is a part of it, whatever the clause says of the other parameter.
func own(cursor: *Cursor, sink: ISink)
    where ends sink
    where sink apart from cursor
{
    discard cursor
    let inside = sink.inner()
    sink.take(inside)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the cursor is a part of the object that the interface shows.
func joined(sink: *Sink)
    where ends sink
{
    walk(ref sink.cursor, sink)     // swc-expected-error {{strict_err_shared_argument}}
}
