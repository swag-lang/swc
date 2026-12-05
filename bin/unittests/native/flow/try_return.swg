#global private

// A 'try' call that is the function's returned value, or a 'try' in a function that also
// holds an unrelated handler. With no cleanup on the failure edge, nothing parks the error
// and the returned call needs no error test of its own; the error still arrives intact,
// cleanup still runs where some is pending, and the error frames stay balanced.

struct TryReturnError
{
    using base: Swag.BaseError
    code:       s32 = 0
}

struct TryReturnParsed
{
    value: f64
    eat:   u32
    ovf:   bool
}

struct TryReturnOwned
{
    tag: u32
}

var tryReturnCleanups: u32
var tryReturnDropped:  u32
var tryReturnSeen:     s32

impl TryReturnOwned
{
    mtd opDrop() { tryReturnDropped += .tag }
}

#[Swag.NoInline]
func tryReturnInner(x: u64)->u32 fail
{
    if x & 1
    {
        fail TryReturnError{base: Swag.BaseError{"odd"}, code: cast(s32, x)}
    }
    return cast(u32, x * 2)
}

#[Swag.NoInline]
func tryReturnInnerParsed(x: u64)->TryReturnParsed fail
{
    if x & 1
    {
        fail TryReturnError{base: Swag.BaseError{"odd"}, code: cast(s32, x)}
    }
    return {value: cast(f64, x), eat: cast(u32, x & 7), ovf: false}
}

#[Swag.NoInline]
func tryReturnInnerOwned(x: u64)->TryReturnOwned fail
{
    if x & 1
    {
        fail TryReturnError{base: Swag.BaseError{"odd"}, code: cast(s32, x)}
    }
    return {tag: cast(u32, x)}
}

func tryReturnCode(err: any?)->s32
{
    if err is TryReturnError as error
    {
        return error.code
    }
    return -1
}

// Register result, expression body.
#[Swag.NoInline]
func tryReturnBare(x: u64)->u32 fail => try tryReturnInner(x)

// Register result returned by a statement, beside an unrelated handler.
#[Swag.NoInline]
func tryReturnBesideCatch(x: u64)->u32 fail
{
    let local = catch tryReturnInner(1) orelse 3
    if local == 4
    {
        return 0
    }
    return try tryReturnInner(x)
}

// Result built in the caller's storage, beside an unrelated handler.
#[Swag.NoInline]
func tryReturnParsed(x: u64)->TryReturnParsed fail
{
    let local = catch tryReturnInner(1) orelse 3
    if local == 4
    {
        return {}
    }
    return try tryReturnInnerParsed(x)
}

// A defer whose scope has closed leaves nothing to run on the later failure edges.
#[Swag.NoInline]
func tryReturnClosedDefer(x: u64)->u32 fail
{
    scope
    {
        defer { tryReturnCleanups += 1 }
    }
    let first = try tryReturnInner(x)
    return first + (try tryReturnInner(x + 2))
}

// A pending defer runs once on each edge.
#[Swag.NoInline]
func tryReturnDefer(x: u64)->u32 fail
{
    defer { tryReturnCleanups += 10 }
    return try tryReturnInner(x)
}

// The returned 'try' inside a handler fails into that handler, not out of the function.
#[Swag.NoInline]
func tryReturnInHandler(x: u64)->u32 fail
{
    catch
    {
        return try tryReturnInner(x)
    }
    {
        tryReturnSeen = tryReturnCode(Swag.err)
    }
    return 100
}

// An inlined function returns to its caller's site, which still tests the error.
func tryReturnInlined(x: u64)->u32 fail => try tryReturnInner(x)

#[Swag.NoInline]
func tryReturnCallsInlined(x: u64)->u32 fail
{
    let value = catch tryReturnInlined(x) orelse 7
    return value + (try tryReturnInlined(x + 2))
}

// A result that owns a drop is dropped by the caller only on success.
#[Swag.NoInline]
func tryReturnOwned(x: u64)->TryReturnOwned fail => try tryReturnInnerOwned(x)

#test
{
    let depth = Swag.getContext().errorIndex
    for 100
    {
        Swag.require(expect tryReturnBare(6) == 12)
        discard catch tryReturnBare(9) { tryReturnSeen = tryReturnCode(Swag.err) }
        Swag.require(tryReturnSeen == 9)

        Swag.require(expect tryReturnBesideCatch(4) == 8)
        discard catch tryReturnBesideCatch(5) { tryReturnSeen = tryReturnCode(Swag.err) }
        Swag.require(tryReturnSeen == 5)

        let parsed = expect tryReturnParsed(6)
        Swag.require(parsed.value == 6 and parsed.eat == 6 and not parsed.ovf)
        discard catch tryReturnParsed(11) { tryReturnSeen = tryReturnCode(Swag.err) }
        Swag.require(tryReturnSeen == 11)
        Swag.require(Swag.getContext().errorIndex == depth)
    }
}

#test
{
    let depth = Swag.getContext().errorIndex
    tryReturnCleanups = 0
    Swag.require(expect tryReturnClosedDefer(2) == 12)
    discard catch tryReturnClosedDefer(3) { tryReturnSeen = tryReturnCode(Swag.err) }
    Swag.require(tryReturnSeen == 3)
    Swag.require(tryReturnCleanups == 2)

    tryReturnCleanups = 0
    Swag.require(expect tryReturnDefer(2) == 4)
    discard catch tryReturnDefer(13) { tryReturnSeen = tryReturnCode(Swag.err) }
    Swag.require(tryReturnSeen == 13)
    Swag.require(tryReturnCleanups == 20)

    tryReturnSeen = 0
    Swag.require(expect tryReturnInHandler(4) == 8)
    Swag.require(tryReturnSeen == 0)
    Swag.require(expect tryReturnInHandler(15) == 100)
    Swag.require(tryReturnSeen == 15)
    Swag.require(Swag.getContext().errorIndex == depth)
}

#test
{
    let depth = Swag.getContext().errorIndex
    Swag.require(expect tryReturnCallsInlined(2) == 12)
    discard catch tryReturnCallsInlined(3) { tryReturnSeen = tryReturnCode(Swag.err) }
    Swag.require(tryReturnSeen == 5)

    tryReturnDropped = 0
    scope
    {
        let owned = expect tryReturnOwned(4)
        Swag.require(owned.tag == 4)
    }
    Swag.require(tryReturnDropped == 4)
    discard catch tryReturnOwned(17) { tryReturnSeen = tryReturnCode(Swag.err) }
    Swag.require(tryReturnSeen == 17)
    Swag.require(tryReturnDropped == 4)
    Swag.require(Swag.getContext().errorIndex == depth)
}
