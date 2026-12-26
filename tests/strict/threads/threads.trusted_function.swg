#global #[Swag.StrictSafety]
#global public
using Core

// What a trusted function says of its locks is believed, and what it does under a lock is still checked.

struct Table
{
    #[Swag.Level("Table")]
    lock:  Swag.Mutex
    #[Swag.GuardedBy("lock")]
    count: u32
}

#[Swag.Trusted("Nobody has the table yet")]
func fills(table: *Table)
    where never locks
{
    Swag.scopedLock(ref table.lock)
    table.count = 1
}

#[Swag.Trusted("It says nothing of its lock")]
func fillsAloud(table: *Table)
{
    Swag.scopedLock(ref table.lock)
    table.count = 1
}

#[Swag.Trusted("The other one is not in use")]
func fillsBoth(first, second: *Table)
    where never locks
{
    Swag.scopedLock(ref first.lock)
    Swag.scopedLock(ref second.lock)     // swc-expected-error {{strict_err_lock_order}}
    first.count  = 1
    second.count = 1
}

func fillsAnother(table, other: *Table)
{
    Swag.scopedLock(ref table.lock)
    table.count = 2
    fillsAloud(other)     // swc-expected-error {{strict_err_lock_order}}
}

// Right.
func fillsWithLock(table, other: *Table)
    where locks Table
{
    Swag.scopedLock(ref table.lock)
    table.count = 2
    fills(other)
}
