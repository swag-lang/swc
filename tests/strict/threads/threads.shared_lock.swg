#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Prices")]
using Core

// A lock that others can hold too gives the storage to read, also through what a call returns.

struct Entry
{
    key, value: u32
}

struct Table
{
    entries: [16] Entry
    count:   u32
}

impl Table
{
    mtd tryFind(key: u32)->maybe *Entry
        where never writes
    {
        for ref entry in .entries where entry.key == key
        {
            return entry
        }

        return null
    }

    mtd add(key, value: u32)
    {
        if .count < .entries.count
        {
            .entries[.count] = {key, value}
            .count += 1
        }
    }
}

#[Swag.Level("Prices")]
var g_Lock: Swag.RWLock

#[Swag.GuardedBy("g_Lock")]
var g_Prices: Table

func raises(key: u32)
{
    Swag.scopedLockShared(ref g_Lock)
    let entry = g_Prices.tryFind(key)
    if entry
    {
        entry.value += 1     // swc-expected-error {{strict_err_unguarded_storage}}
    }
}

func adds(key: u32)
{
    Swag.scopedLockShared(ref g_Lock)
    g_Prices.add(key, 1)     // swc-expected-error {{strict_err_unguarded_storage}}
}

func addsLater(key: u32)
{
    var price = 0_u32
    scope
    {
        Swag.scopedLockShared(ref g_Lock)
        price = g_Prices.count
    }

    Swag.scopedLock(ref g_Lock)
    g_Prices.add(key, price)     // swc-expected-error {{strict_err_stale_value}}
}

// Right.
func priceOf(key: u32)->u32
{
    Swag.scopedLockShared(ref g_Lock)
    let entry = g_Prices.tryFind(key)
    return entry ? entry.value : 0
}

// Right: it looks again with the lock that nobody shares, and the first one is given back.
func finds(key: u32)->u32
{
    scope
    {
        Swag.scopedLockShared(ref g_Lock)
        if let known = g_Prices.tryFind(key)
        {
            return known.value
        }
    }

    Swag.scopedLock(ref g_Lock)
    if let known = g_Prices.tryFind(key)
    {
        known.value += 1
        return known.value
    }

    g_Prices.add(key, 1)
    return 1
}
