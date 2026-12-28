#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
using Core

// Nobody knows what is behind an interface, so that only the clause 'apart from' tells that something else has no way there.

struct Cursor
{
    at: u64
}

struct Reader
{
    #[Swag.View]
    cursor: *Cursor
}

interface ISink
{
    mtd take(cursor: *Cursor)
        where ends me
        where me apart from cursor
}

// Right: the callers prove it, and each call says it again.
private func walk(cursor: *Cursor, sink: ISink)
    where ends sink
    where sink apart from cursor
{
    sink.take(cursor)
    sink.take(cursor)
}

func walks(cursor: *Cursor, sink: ISink)
    where ends sink
    where sink apart from cursor
{
    walk(cursor, sink)
}

// Right: what a field of the object shows goes with it.
func walksField(reader: *const Reader, sink: ISink)
    where ends sink
    where sink apart from reader
{
    sink.take(reader.cursor)
}

// Right: a new object is nowhere else.
func walksNew(sink: ISink)
    where ends sink
{
    var cursor: Cursor
    sink.take(ref cursor)
}

// Wrong: the cursor can be a part of the object behind the interface.
func walksUntold(cursor: *Cursor, sink: ISink)
    where ends sink
{
    sink.take(cursor)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the clause is about the other cursor.
func walksOther(cursor, other: *Cursor, sink: ISink)
    where ends sink
    where sink apart from other
{
    other.at = 1
    sink.take(cursor)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the cursor comes from the sink itself.
interface ISource
{
    mtd cursor()->*Cursor
        where result from me

    mtd take(cursor: *Cursor)
        where ends me
        where me apart from cursor
}

func walksOwn(source: ISource)
    where ends source
{
    source.take(source.cursor())     // swc-expected-error {{strict_err_shared_argument}}
}
