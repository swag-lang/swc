#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Cache")]
using Core

// A task ends what its closure owns, and this can take a lock as its body does.

#[Swag.Level("Cache")]
var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
var g_Count: u32

#[Swag.NoCopy]
struct Ticket
{
    number: u32
}

impl Ticket
{
    mtd opDrop()
        where locks Cache
    {
        Swag.scopedLock(ref g_Lock)
        g_Count += .number
    }
}

func joinsUnderTheLock(ticket: #move Ticket) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|#move ticket|() { Swag.assert(ticket.number != 0); })
    Swag.scopedLock(ref g_Lock)
    try group.join()     // swc-expected-error {{strict_err_lock_order}}
}

func startsUnderTheLock(ticket: #move Ticket) fail
{
    var group: Swag.TaskGroup
    scope
    {
        Swag.scopedLock(ref g_Lock)
        group.spawn(func|#move ticket|() { Swag.assert(ticket.number != 0); })     // swc-expected-error {{strict_err_lock_order}}
    }

    try group.join()
}

// Right: the lock is free when the task ends.
func waitsWithoutTheLock(ticket: #move Ticket)->u32 fail
{
    var group: Swag.TaskGroup
    group.spawn(func|#move ticket|() { Swag.assert(ticket.number != 0); })
    try group.join()
    Swag.scopedLock(ref g_Lock)
    return g_Count
}

// Right: the end of a promise takes no lock of the program.
func givesUnderTheLock(giver: #move Swag.Promise!{u32}) fail
{
    Swag.scopedLock(ref g_Lock)
    var group: Swag.TaskGroup
    group.spawn(func|#move giver|() { giver.give(1); })
    try group.join()
    g_Count += 1
}
