// Closure capture codegen coverage.
//
// An escaping closure keeps its captured variables live across a loop and a set
// of calls, then builds a *nested* closure that re-captures the same variables.
// Reading a capture means dereferencing the closure context pointer (plus the
// capture offset); the context pointer must survive the whole body, including
// loops and calls, and every capture read/write must target the same storage.
//
// This guards the closure-context / capture-address codegen exercised by the
// GUI Properties color editor (Properties.constructColor), whose much larger
// register pressure once made the register allocator reload a stale capture
// context and corrupt the captured pointers.

#global private

struct Box { v: u32, a: u8 }

var g_outer: maybe func||(u32)
var g_inner: maybe func||(u32)
var g_sink:  u32

// The closures under test are stored in globals, so what they capture has to outlive the
// frame that builds them: the subject storage lives here rather than in the '#test' body.
// Register pressure and capture-context reloads are what this file guards, and neither
// depends on where the captured boxes are allocated.
var g_owner: Owner
var g_color: Box
var g_item:  Box

#[Swag.NoInline]
func blend(x, y: u32)->u32 => ((x << 1) ^ (y >> 1) ^ (x & y)) & 0xFFFFFF

struct Owner { tag: u32, pop: maybe *Box }

impl Owner
{
    // Mirrors the shape of Properties.constructColor's color popup handler:
    // - captures `me` (-> prop), two pointers and two bools;
    // - uses captures early, then runs a loop with calls;
    // - builds a nested closure that re-captures everything and writes back
    //   through the captured pointers.
    mtd build(color: *Box, item: *Box, opaque: bool, keepAlpha: bool)
    {
        let prop = me
        g_outer = func|prop, color, item, opaque, keepAlpha|(_: u32)
        {
            // Early capture use.
            prop.pop = item
            color.v  = blend(color.v, 1)
            var flag = 0_u32
            if opaque
            {
                flag |= 1
            }
            if keepAlpha
            {
                flag |= 2
            }
            item.a = cast(u8, flag)

            // Keep the captures live across a loop with calls.
            var acc: [9] u32
            var a = 1_u32
            var b = 2_u32
            var c = 3_u32
            var d = 4_u32
            for i in 9
            {
                a      = blend(a, b)
                b      = blend(b, c)
                c      = blend(c, d)
                d      = blend(d, cast(u32, i))
                acc[i] = a ^ b ^ c ^ d ^ flag
            }
            var s = 0_u32
            for i in 9
            {
                s ^= acc[i]
            }
            g_sink ^= s

            // Late: nested closure re-capturing the same variables.
            g_inner = func|prop, color, item, opaque, keepAlpha|(val: u32)
            {
                var result = val
                if opaque
                {
                    result |= 0x10
                }
                else if keepAlpha
                {
                    result |= 0x20
                }
                color.v = result + prop.tag
                item.v  = result
            }
        }
    }
}

#test
{
    g_owner.tag = 7
    g_owner.build(ref g_color, ref g_item, true, false)

    let outerFn = unwrap g_outer
    outerFn(0)
    // The early use must have written through the captured pointers.
    Swag.require(g_owner.pop == ref g_item)
    Swag.require(g_item.a == 1)

    let innerFn = unwrap g_inner
    innerFn(5)
    // The nested closure must write through the re-captured pointers.
    Swag.require(g_color.v == (5 | 0x10) + 7)
    Swag.require(g_item.v == (5 | 0x10))
}
