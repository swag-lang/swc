#global private

// A propagating 'try' carries its failure to the function's own exit. With no cleanup
// between the failure and that exit, nothing parks the error; with a pending 'defer',
// a droppable local or a nested handler, cleanup runs first and the error still arrives.

struct TryForwardError
{
    using base: Swag.BaseError
    code:       s32 = 0
}

struct TryForwardParsed
{
    value: f64
    eat:   u32
    ovf:   bool
}

#[Swag.NoCopy]
struct TryForwardGuard
{
    tag: u32
}

var tryForwardCleanups: u32
var tryForwardDropped:  u32
var tryForwardSeen:     s32

impl TryForwardGuard
{
    mtd opDrop() { tryForwardDropped += .tag }
}

#[Swag.NoInline]
func tryForwardInner(x: u64)->TryForwardParsed fail
{
    if x & 1
    {
        fail TryForwardError{base: Swag.BaseError{"odd"}, code: cast(s32, x)}
    }
    return {value: cast(f64, x), eat: cast(u32, x & 7), ovf: false}
}

func tryForwardCode(err: any?)->s32
{
    if err is TryForwardError as error
    {
        return error.code
    }
    return -1
}

// No defer, no droppable local, no handler: the failure edge is a plain return.
#[Swag.NoInline]
func tryForwardBare(x: u64)->TryForwardParsed fail => try tryForwardInner(x)

func tryForwardBareBlock(x: u64)->u32 fail
{
    let parsed = try tryForwardInner(x)
    return parsed.eat
}

// A pending defer runs on both edges.
func tryForwardDefer(x: u64)->u32 fail
{
    defer { tryForwardCleanups += 1 }
    let parsed = try tryForwardInner(x)
    return parsed.eat
}

// The defer of the outer scope runs, the one not reached yet does not.
func tryForwardNested(x, y: u64)->u32 fail
{
    defer { tryForwardCleanups += 1 }
    var total = 0_u32
    scope
    {
        let first = try tryForwardInner(x)
        total += first.eat
        scope
        {
            defer { tryForwardCleanups += 10 }
            let second = try tryForwardInner(y)
            total += second.eat
        }
    }
    return total
}

// A cleanup that handles its own failure must not dismiss the error being propagated.
func tryForwardDeferCatches(x: u64)->u32 fail
{
    defer
    {
        let ignored = catch tryForwardInner(1) orelse TryForwardParsed{}
        tryForwardCleanups += 1 + ignored.eat
    }
    let parsed = try tryForwardInner(x)
    return parsed.eat
}

func tryForwardDrop(x: u64)->u32 fail
{
    let guard  = TryForwardGuard{tag: 5}
    let parsed = try tryForwardInner(x)
    return parsed.eat + guard.tag
}

// A handler elsewhere in the function does not change where the forwarded failure goes.
func tryForwardBesideCatch(x: u64)->u32 fail
{
    let local  = catch tryForwardInner(1) orelse TryForwardParsed{eat: 3}
    let parsed = try tryForwardInner(x)
    return parsed.eat + local.eat
}

#test
{
    let depth = Swag.getContext().errorIndex
    for 100
    {
        let parsed = expect tryForwardBare(6)
        Swag.require(parsed.value == 6 and parsed.eat == 6 and not parsed.ovf)
        discard catch tryForwardBare(9) { tryForwardSeen = tryForwardCode(Swag.err) }
        Swag.require(tryForwardSeen == 9)
        Swag.require(Swag.getContext().errorIndex == depth)

        Swag.require(expect tryForwardBareBlock(4) == 4)
        discard catch tryForwardBareBlock(3) { tryForwardSeen = tryForwardCode(Swag.err) }
        Swag.require(tryForwardSeen == 3)
        Swag.require(Swag.getContext().errorIndex == depth)
    }
}

#test
{
    let depth = Swag.getContext().errorIndex
    tryForwardCleanups = 0
    Swag.require(expect tryForwardDefer(2) == 2)
    discard catch tryForwardDefer(7) { tryForwardSeen = tryForwardCode(Swag.err) }
    Swag.require(tryForwardSeen == 7)
    Swag.require(tryForwardCleanups == 2)

    tryForwardCleanups = 0
    Swag.require(expect tryForwardNested(2, 4) == 6)
    Swag.require(tryForwardCleanups == 11)

    tryForwardCleanups = 0
    discard catch tryForwardNested(3, 4) { tryForwardSeen = tryForwardCode(Swag.err) }
    Swag.require(tryForwardSeen == 3)
    Swag.require(tryForwardCleanups == 1)

    tryForwardCleanups = 0
    discard catch tryForwardNested(2, 11) { tryForwardSeen = tryForwardCode(Swag.err) }
    Swag.require(tryForwardSeen == 11)
    Swag.require(tryForwardCleanups == 11)
    Swag.require(Swag.getContext().errorIndex == depth)
}

#test
{
    let depth = Swag.getContext().errorIndex
    tryForwardCleanups = 0
    Swag.require(expect tryForwardDeferCatches(4) == 4)
    discard catch tryForwardDeferCatches(13) { tryForwardSeen = tryForwardCode(Swag.err) }
    Swag.require(tryForwardSeen == 13)
    Swag.require(tryForwardCleanups == 2)

    tryForwardDropped = 0
    Swag.require(expect tryForwardDrop(2) == 7)
    discard catch tryForwardDrop(15) { tryForwardSeen = tryForwardCode(Swag.err) }
    Swag.require(tryForwardSeen == 15)
    Swag.require(tryForwardDropped == 10)

    Swag.require(expect tryForwardBesideCatch(2) == 5)
    discard catch tryForwardBesideCatch(17) { tryForwardSeen = tryForwardCode(Swag.err) }
    Swag.require(tryForwardSeen == 17)
    Swag.require(Swag.getContext().errorIndex == depth)
}
