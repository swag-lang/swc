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
    for i in 64
    {
        values[i] = i + seed
    }

    return values[seed % 64]
}

#[Swag.NoInline]
func openOrEmpty(live: *s32, ready: bool)->Tracked
{
    let result = catch open(live, ready) { return {} }
    return result
}

#[Swag.NoInline]
func openOrOther(live, other: *s32, ready: bool)->Tracked
{
    var result = catch open(live, ready) { return track(other) }
    return result
}

#[Swag.Inline]
func openInline(live: *s32, ready: bool)->Tracked
{
    let result = catch open(live, ready) { return {} }
    return result
}

#[Swag.NoInline]
func openLast(live: *s32, count: s32)->Tracked
{
    for i in count
    {
        let result = catch open(live, i == 2) { continue }
        return result
    }

    return {}
}

#test
{
    for ready in [true, false]
    {
        var live, other: s32
        let expected: s32 = ready ? 1 : 0
        discard fillStack(3)
        {
            let value = openOrEmpty(ref live, ready)
            Swag.require(live == expected and (value.live != null) == ready)
        }

        Swag.require(live == 0)
        discard fillStack(3)
        {
            let value = openOrOther(ref live, ref other, ready)
            Swag.require(live == expected and other == 1 - expected and value.live != null)
        }

        Swag.require(live == 0 and other == 0)
        discard fillStack(3)
        {
            let value = openInline(ref live, ready)
            Swag.require(live == expected and (value.live != null) == ready)
        }

        Swag.require(live == 0)
        discard fillStack(3)
        {
            let value = openLast(ref live, ready ? 4 : 2)
            Swag.require(live == expected and (value.live != null) == ready)
        }

        Swag.require(live == 0)
    }
}
