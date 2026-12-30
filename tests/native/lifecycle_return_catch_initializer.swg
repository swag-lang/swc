#global private

// The handler of a 'catch' that initializes a local can leave before the local holds a value.
// Returning the local later must not make that early exit release it.

struct Tracked
{
    live: maybe *s32
}

impl Tracked
{
    mtd opDrop()
    {
        if let live = .live
        {
            deref live -= 1
        }

        .live = null
    }
}

func track(live: *s32)->Tracked
{
    deref live += 1
    return {live}
}

#[Swag.NoInline]
func open(live: *s32, ready: bool)->Tracked fail
{
    if not ready
    {
        fail Swag.BaseError{"not ready"}
    }

    return track(live)
}

// Leaves values that are no address where the next call puts its locals.
#[Swag.NoInline]
func fillStack(seed: u64)->u64
{
    var values: [64] u64
    for i in 64_u32
    {
        values[i] = i + seed
    }

    return values[seed % 64]
}

#[Swag.NoInline]
func openOrEmpty(live: *s32, ready: bool)->Tracked
{
    let result = catch open(live, ready) orelse return {}
    return result
}

#[Swag.NoInline]
func openOrOther(live, other: *s32, ready: bool)->Tracked
{
    var result = catch open(live, ready) orelse return track(other)
    return result
}

#[Swag.Inline]
func openInline(live: *s32, ready: bool)->Tracked
{
    let result = catch open(live, ready) orelse return {}
    return result
}

#[Swag.NoInline]
func openLast(live: *s32, count: s32)->Tracked
{
    for i in count
    {
        let result = catch open(live, i == 2) orelse continue
        return result
    }

    return {}
}

func checkEmpty(ready: bool)
{
    var live: s32
    defer Swag.require(live == 0)
    discard fillStack(3)
    let value = openOrEmpty(ref live, ready)
    Swag.require(live == (ready ? 1 : 0) and (value.live != null) == ready)
}

func checkOther(ready: bool)
{
    var live, other: s32
    defer Swag.require(live == 0 and other == 0)
    discard fillStack(3)
    let value = openOrOther(ref live, ref other, ready)
    Swag.require(live == (ready ? 1 : 0) and other == (ready ? 0 : 1) and value.live != null)
}

func checkInline(ready: bool)
{
    var live: s32
    defer Swag.require(live == 0)
    discard fillStack(3)
    let value = openInline(ref live, ready)
    Swag.require(live == (ready ? 1 : 0) and (value.live != null) == ready)
}

func checkLoop(ready: bool)
{
    var live: s32
    defer Swag.require(live == 0)
    discard fillStack(3)
    let value = openLast(ref live, ready ? 4 : 2)
    Swag.require(live == (ready ? 1 : 0) and (value.live != null) == ready)
}

#test
{
    for ready in [true, false]
    {
        checkEmpty(ready)
        checkOther(ready)
        checkInline(ready)
        checkLoop(ready)
    }
}
