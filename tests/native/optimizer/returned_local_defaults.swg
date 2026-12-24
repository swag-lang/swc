#global private

// A local built in the caller's storage is cleared where it is declared, then given its field
// defaults, then filled field by field. A clear whose bytes later stores all write again is
// dead, even when no single store covers it whole. A byte that no later store writes, a read
// of the local, a call, and a handed-out address each keep what the clear and the defaults
// wrote before them.

struct Defaults
{
    a: s64 = 1
    b: s32 = 2
    c: u8  = 3
    d: s64 = 4
    e: s64 = 5
}

// The defaults cover the padding after 'a' and after 'c'; the clear must still leave 'd' zero.
struct Padded
{
    a: u8  = 1
    b: s64 = 7
    c: u16 = 9
    d: s64
}

union Overlay
{
    x: s64
    y: u32
    z: [2] s64
}

// Writing 'y' leaves the upper bytes of 'x' and all of 'z[1]' to the clear.
struct Holds
{
    tag:  u32 = 5
    over: Overlay
    tail: s64 = 6
}

var LifeDrops: s32

struct Life
{
    a: s64 = 11
    b: s64 = 12
    c: s64 = 13
    d: s64
}

impl Life
{
    mtd opDrop()
    {
        LifeDrops += 1
    }
}

var Seen: s64

#[Swag.NoInline]
func observe(p: *Defaults)
{
    Seen = p.b + p.c
}

#[Swag.NoInline]
func tick()
{
    Seen += 1
}

#[Swag.NoInline]
func partial(x: s64)->Defaults
{
    var r: Defaults
    r.a = x
    r.e = x + 4
    return r
}

#[Swag.NoInline]
func padded(x: s64)->Padded
{
    var r: Padded
    r.b = x
    return r
}

#[Swag.NoInline]
func overlay(x: s64)->Holds
{
    var r: Holds
    r.over.y = cast(u32, x & 0xFFFF_FFFF)
    r.tail   = x
    return r
}

// The read of 'z[1]' sees bytes only the clear wrote.
#[Swag.NoInline]
func overlayRead(x: s64)->Holds
{
    var r: Holds
    r.tail   = r.over.z[1] + x
    r.over.y = cast(u32, x)
    return r
}

#[Swag.NoInline]
func life(x: s64)->Life
{
    var r: Life
    r.a = x
    r.d = x + 1
    return r
}

#[Swag.NoInline]
func readBetween(x: s64)->Defaults
{
    var r: Defaults
    let old = r.b
    r.a = x + old
    r.b = cast(s32, x)
    return r
}

#[Swag.NoInline]
func callBetween(x: s64)->Defaults
{
    var r: Defaults
    tick()
    r.a = x
    r.b = cast(s32, x)
    return r
}

#[Swag.NoInline]
func escapeBetween(x: s64)->Defaults
{
    var r: Defaults
    observe(ref r)
    r.a = x
    r.b = cast(s32, x)
    r.c = 0
    return r
}

#test
{
    let p = partial(10)
    Swag.require(p.a == 10 and p.b == 2 and p.c == 3 and p.d == 4 and p.e == 14)

    // Storage that held other bytes before the call must come back with its padding cleared.
    var q: Padded
    Swag.memset(ref q, 0xAB, #sizeof(Padded))
    q = padded(10)
    Swag.require(q.a == 1 and q.b == 10 and q.c == 9 and q.d == 0)
    let qBytes = cast([*] const u8, ref q)
    for i in 1 until 8
    {
        Swag.require(qBytes[i] == 0)
    }

    var h: Holds
    Swag.memset(ref h, 0xCD, #sizeof(Holds))
    h = overlay(0x1_0000_0007)
    Swag.require(h.tag == 5 and h.over.y == 7 and h.over.x == 7 and h.over.z[1] == 0 and h.tail == 0x1_0000_0007)

    let hr = overlayRead(40)
    Swag.require(hr.tail == 40 and hr.over.x == 40 and hr.over.z[1] == 0 and hr.tag == 5)

    scope
    {
        let l = life(10)
        Swag.require(l.a == 10 and l.b == 12 and l.c == 13 and l.d == 11)
    }
    Swag.require(LifeDrops == 1)

    let rb = readBetween(10)
    Swag.require(rb.a == 12 and rb.b == 10 and rb.c == 3)

    Seen = 0
    let cb = callBetween(10)
    Swag.require(cb.a == 10 and cb.b == 10 and cb.c == 3 and cb.e == 5 and Seen == 1)

    let eb = escapeBetween(10)
    Swag.require(eb.a == 10 and eb.b == 10 and eb.c == 0 and eb.e == 5 and Seen == 5)
}
