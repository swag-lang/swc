#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
using Core

// Only a function that has the lock ends what this lock guards. A call that receives a part of it without asking for a lock cannot, and does not let
// it out: the function that ends several parts at once owes no clause, as the one that ends one part.

struct Face
{
    points: Array!{u32}
    tags:   Array!{u8}
}

impl Face
{
    mtd load(count: u64)
        where ends me
    {
        .points.clear()
        .points.add(cast(u32, count))
        .tags.clear()
    }

    mtd loadWith(count: u64, code: func||())->u64
        where ends me
    {
        .load(count)
        code()
        return .points.count
    }

    mtd const shown()->[..] const u32
        where result from me => .points.toSlice()
}

struct Work
{
    lock: Swag.Mutex
    #[Swag.Owns, Swag.GuardedBy("lock")]
    private late face: *Face
}

impl Work
{
    // Right: the object ends with its field.
    mtd opDrop()
        where drops Face
        where waits
    {
        Swag.scopedLock(ref .lock)
        Memory.delete(.face)
    }

    // Right: one part, then all of them.
    mtd loadPart()
        where waits
    {
        Swag.scopedLock(ref .lock)
        .face.points.clear()
    }

    mtd loadAll(count: u64)
        where waits
    {
        Swag.scopedLock(ref .lock)
        .face.load(count)
    }

    // Right: the view is taken again.
    mtd loadsThenShows()->u32
        where waits
    {
        Swag.scopedLock(ref .lock)
        .face.load(1)
        let points = .face.shown()
        return points.count ? points[0] : 0
    }

    // Wrong: the view shows what the call ends.
    mtd showsThenLoads()->u32
        where waits
    {
        Swag.scopedLock(ref .lock)
        let points = .face.shown()
        .face.load(1)
        return points.count ? points[0] : 0     // swc-expected-error {{strict_err_ended_view}}
    }
}

struct Other
{
    lock: Swag.Mutex
    #[Swag.Owns, Swag.GuardedBy("lock")]
    private late face: *Face
}

// Wrong: this one has the lock, and can end what it receives.
func replaces(face: *Face, other: *Other)->u64
    where holds other.lock
    where drops Face
{
    other.replace()
    return face.points.count
}

impl Other
{
    // Wrong: the field still has the object when a function reads it.
    mtd opDrop()
        where drops Face
        where waits
    {
        Swag.scopedLock(ref .lock)
        Memory.delete(.face)     // swc-expected-error {{strict_err_escaping_view}}
        discard .count()
    }

    mtd const count()->u64
        where holds .lock => .face.points.count

    mtd replace()
        where holds .lock
        where drops Face
    {
        let old = .face
        .face = Memory.new!{Face}()
        Memory.delete(old)     // swc-expected-error {{strict_err_missing_clause}}
    }

    mtd gives()->u64
        where drops Face
        where waits
    {
        Swag.scopedLock(ref .lock)
        return replaces(.face, me)     // swc-expected-error {{strict_err_shared_argument}}
    }

    // Wrong: so can the code that it runs.
    mtd givesCode()->u64
        where drops Face
        where waits
    {
        Swag.scopedLock(ref .lock)
        return .face.loadWith(1, func|other = me|() { other.replace(); })     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
    }

    // Wrong: the view leaves without the lock.
    mtd letsOut()->[..] const u32
        where waits
        where result from me
    {
        Swag.scopedLock(ref .lock)
        return .face.shown()     // swc-expected-error {{strict_err_ended_view}}
    }
}
