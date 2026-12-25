#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Cache", "Global")]
using Core

// The address of a guarded number ends with the lock too, and what the lock does not guard stays.

struct Pair
{
    first:  u64
    second: u64
}

struct Cache
{
    #[Swag.GuardedBy("lock")]
    count: u64
    name:  String
    #[Swag.Level("Cache")]
    lock:  Swag.Mutex
    #[Swag.GuardedBy("lock")]
    pair:  Pair
}

#[Swag.Level("Global")]
var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
var g_Count: u64

#[Swag.GuardedBy("g_Lock")]
var g_Items: Array!{u64}

func numberLeaves(cache: *Cache)
{
    var held: maybe *const u64
    scope
    {
        Swag.scopedLock(ref cache.lock)
        held = ref cache.count
    }

    if held     // swc-expected-error {{strict_err_ended_view}}
    {
        discard deref held
    }
}

func partLeaves(cache: *Cache)
{
    var held: maybe *const u64
    scope
    {
        Swag.scopedLock(ref cache.lock)
        held = ref cache.pair.second
    }

    if held     // swc-expected-error {{strict_err_ended_view}}
    {
        discard deref held
    }
}

func variablesLeave()
{
    var held: maybe *const u64
    var items: [..] const u64
    scope
    {
        Swag.scopedLock(ref g_Lock)
        held  = ref g_Count
        items = g_Items.toSlice()
    }

    if held     // swc-expected-error {{strict_err_ended_view}}
    {
        discard deref held
    }

    discard items.count     // swc-expected-error {{strict_err_ended_view}}
}

func shown()->[..] const u64
    where holds g_Lock
{
    return g_Items.toSlice()
}

func throughAFunction()
{
    var items: [..] const u64
    scope
    {
        Swag.scopedLock(ref g_Lock)
        items = shown()
    }

    discard items.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: nothing guards the name, and the lock can be taken again through another address.
func keepsTheRest(cache: *Cache)->u64
{
    let text  = cache.name.toString()
    let other = cache
    scope
    {
        Swag.scopedLock(ref cache.lock)
        cache.count += 1
    }

    scope
    {
        Swag.scopedLock(ref other.lock)
        other.count += 1
    }

    return text.count + other.name.toString().count
}

// Right: a number is a copy.
func copies(cache: *Cache)->u64
{
    Swag.scopedLock(ref cache.lock)
    let count = cache.count
    return count
}

// Right: this function takes the lock itself, so that who calls it has no view of the items.
public func empties()
{
    Swag.scopedLock(ref g_Lock)
    g_Items.clear()
}
