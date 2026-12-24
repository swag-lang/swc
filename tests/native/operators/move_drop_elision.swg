#global private

// Drop elision: when the source of a '#move' is a plain local that is provably never
// used again (no read/write after the move, no address escape, move not inside a
// branch or loop below the declaration), the compiler elides both the reset of the
// source and its scope-exit drop: 'opDrop' is NOT called on the reset value.

var DropCount: u32 = 0
var DropTrace: s64 = 0
var g_sink:    s32 = 0
var g_cond         = true

func resetHooks()
{
    DropCount = 0
    DropTrace = 0
}

struct Tracked
{
    value: s32 = 5
}

impl Tracked
{
    mtd opDrop()
    {
        DropCount += 1
        DropTrace = DropTrace * 100 + cast(s64, .value)
    }

    mtd opPostMove()
    {
        .value += 20
    }

    #[Swag.Inline]
    mtd const opCount()->u64 => cast(u64, .value)
}

// The source is dead after the move: its reset and scope drop are elided.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{3}
        var dst = Tracked{7}
        dst = #move src
    }
    // Drops: 'dst' as assignment target (7), 'dst' at scope exit (3+20). 'src': elided.
    Swag.require(DropCount == 2)
    Swag.require(DropTrace == 723)
}

// A read after the move keeps the documented reset semantics: no elision.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{3}
        var dst = Tracked{7}
        dst    = #move src
        g_sink = src.value
    }
    Swag.require(g_sink == 5)     // reset to defaults
    Swag.require(DropCount == 3)
    Swag.require(DropTrace == 72305)
}

// A move inside a branch does not post-dominate the scope exit: no elision.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{3}
        var dst = Tracked{7}
        if g_cond
        {
            dst = #move src
        }
    }
    Swag.require(DropCount == 3)
    Swag.require(DropTrace == 72305)
}

// A taken address can outlive the move: no elision.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{3}
        var dst = Tracked{7}
        let p   = ref src
        g_sink = p.value
        dst    = #move src
    }
    Swag.require(g_sink == 3)
    Swag.require(DropCount == 3)
    Swag.require(DropTrace == 72305)
}

// A move inside a loop below the declaration re-reads the source next iteration: no elision.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{3}
        var dst = Tracked{7}
        for var i = 0; i < 1; i += 1
        {
            dst = #nodrop #move src
        }
    }
    Swag.require(DropCount == 2)
    Swag.require(DropTrace == 2305)
}

// Elision also applies to the 'var a = #move b' initialization form.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{3}
        var dst = #move src
        g_sink = dst.value
    }
    Swag.require(g_sink == 23)
    Swag.require(DropCount == 1)
    Swag.require(DropTrace == 23)
}

// Only the LAST move of a chain elides: the first one keeps the reset semantics.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{3}
        var d1  = Tracked{6}
        var d2  = Tracked{7}
        d1 = #move src
        d2 = #move src     // moves the reset value (5); 'src' then elided
    }
    // Drops: d1 target (6), d2 target (7), scope: d2 (5+20), d1 (3+20). src: elided.
    Swag.require(DropCount == 4)
    Swag.require(DropTrace == 6072523)
}

// Leaving a nested block restores the declaration owner of later locals.
#test
{
    resetHooks()
    scope
    {
        scope
        {
            var innerSource = Tracked{1}
            var innerTarget = #move innerSource
            g_sink = innerTarget.value
        }
        var source = Tracked{3}
        var target = #move source
        g_sink = target.value
    }
    Swag.require(g_sink == 23)
    Swag.require(DropCount == 2)
    Swag.require(DropTrace == 2123)
}

// '#relocate' abandons the bits of its source. A local that is provably dead after the
// relocation skips its scope drop; counting it first only borrows it.
#test
{
    resetHooks()
    scope
    {
        var buffer: [2] Tracked = [Tracked{1}, Tracked{2}]
        var value:  Tracked
        value     = #relocate buffer[1]
        g_sink    = cast(s32, value.count)
        buffer[1] = #relocate value
    }
    // Drops: the buffer at scope exit, 1 and 2+20+20. 'value': elided.
    Swag.require(g_sink == 22)
    Swag.require(DropCount == 2)
    Swag.require(DropTrace == 142)
}

// The initialization form ends the source's lifetime the same way.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{4}
        g_sink = cast(s32, src.count)
        var dst = #relocate src
    }
    Swag.require(g_sink == 4)
    Swag.require(DropCount == 1)
    Swag.require(DropTrace == 24)
}

// A relocated local whose lifetime goes on is reset to its defaults, so a reassignment
// drops the default, and the local is dropped once more with its new value.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{3}
        var dst: Tracked
        dst = #relocate src
        src = Tracked{7}
    }
    // Drops: the reset 'src' as assignment target (5), then 'dst' (3+20) and 'src' (7+20).
    Swag.require(DropCount == 3)
    Swag.require(DropTrace == 52327)
}

// The same holds for a reassignment through a pointer taken after the relocation.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{3}
        var dst: Tracked
        dst = #relocate src
        let ptr = ref src
        deref ptr = Tracked{8}
    }
    Swag.require(DropCount == 3)
    Swag.require(DropTrace == 52328)
}

// A relocation inside a branch cannot end the lifetime: the source is reset, then dropped.
#test
{
    resetHooks()
    scope
    {
        var src = Tracked{6}
        var dst: Tracked
        if g_cond
        {
            dst = #relocate src
        }
    }
    Swag.require(DropCount == 2)
    Swag.require(DropTrace == 2605)
}
