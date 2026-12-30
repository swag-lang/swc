#global #[Swag.StrictSafety]
#global private

tls var g_SharedTestDrops: u32

struct Tracked
{
    value: u32
}

impl Tracked
{
    mtd opDrop()
    {
        if .value
        {
            g_SharedTestDrops += 1
        }
    }
}

// Copies share one value, which goes with the last of them.
#test
{
    g_SharedTestDrops = 0
    scope
    {
        var last: Shared!{Tracked}
        Swag.require(not last.hasValue() and last.ownerCount() == 0 and not last.get() and not last.getMutable())
        scope
        {
            let first = Shared!{Tracked}.create({value: 7})
            Swag.require(first.ownerCount() == 1)
            last = first
            Swag.require(first.ownerCount() == 2 and last.ownerCount() == 2)
            first.getMutable()!.value = 9
        }

        Swag.require(g_SharedTestDrops == 0)
        Swag.require(last.hasValue() and last.ownerCount() == 1 and last.get()!.value == 9)
    }

    Swag.require(g_SharedTestDrops == 1)
}
