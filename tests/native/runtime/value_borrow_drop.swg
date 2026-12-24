#global private
// These fixtures exercise the guard itself, which the release preset leaves off.
#global #[Swag.Safety(.ValueBorrow, true)]

// An owner whose worker keeps one of its fields borrowed until the destructor asks it to stop.
struct Settings
{
    first:  u64
    second: u64
}

#[Swag.NoCopy]
struct BusyOwner
{
    settings: Settings = Settings{3, 5}
    lastRead: Swag.AtomicValue!{u64}
    borrowed: Swag.Semaphore
    stopping: Swag.Semaphore
    executor: Swag.Executor
    work:     Swag.Work
}

impl BusyOwner
{
    // Compile-time execution would run the work inside its submission, with nobody to stop it.
    mtd start()
    {
        if Swag.jit()
        {
            return
        }

        .executor.start()
        let owner = me
        .work.submit(func|owner|() { holdSettings(owner.settings, owner) }, executor: ref .executor)
        .borrowed.acquire()
    }

    mtd opDrop()
    {
        .stopping.release()
        .work.wait()
        .executor.close()
    }
}

struct Holder
{
    owner: BusyOwner
}

#[Swag.NoInline]
func holdSettings(settings: Settings, owner: *BusyOwner)
{
    owner.borrowed.release()
    owner.stopping.acquire()

    // The borrow outlives the request to stop: the destructor waits for this last read.
    owner.lastRead.store(settings.second)
}

// The owners are reached through a pointer: the guard of a write to the current frame is elided.
#[Swag.NoInline]
func dropOwner(owner: *BusyOwner)
{
    Swag.drop(owner)
}

#[Swag.NoInline]
func dropHolder(holder: *Holder)
{
    Swag.drop(holder)
}

#[Swag.NoInline]
func dropOwners(owners: [*] BusyOwner, count: u64)
{
    Swag.drop(owners, count)
}

#[Swag.NoInline]
func replaceOwner(owner: *BusyOwner)
{
    deref owner = BusyOwner{settings: Settings{7, 11}}
}

// The destructor ends the borrow, so dropping the owner is not a conflict.
#test
{
    var owner: BusyOwner
    owner.start()
    dropOwner(ref owner)
    Swag.init(ref owner)
}

// Neither is dropping a value that only contains such an owner.
#test
{
    var holder: Holder
    holder.owner.start()
    dropHolder(ref holder)
    Swag.init(ref holder)
}

#test
{
    var owners: [2] BusyOwner
    owners[0].start()
    owners[1].start()
    dropOwners(ref owners[0], 2)
    Swag.init(ref owners)
}

// Replacing the owner drops the busy one before writing the new one.
#test
{
    var owner: BusyOwner
    owner.start()
    replaceOwner(ref owner)
    Swag.require(owner.settings.first == 7 and owner.lastRead.load() == 0)
}
