#global #[Swag.StrictSafety]
// Default values of large structs and arrays, which the compiler does not store whole.

#test
{
    // The fields around and inside large zeros keep their values, whatever holds them.
    let source =
        """
            struct Small { a: s32 = 7, b: s32 }
            struct Large
            {
                first: s32 = 3
                bytes: [8192] u8
                small: Small
                last:  s64 = -2
            }
            struct Around { head: s32 = 11, inner: Large, tail: s32 = 13 }
            struct Zeros { bytes: [8192] u8, count: s32 }

            func sum(bytes: [..] const u8)->u64
            {
                var result = 0_u64
                for b in bytes { result += b }
                return result
            }

            func dirty()
            {
                var bytes: [20000] u8
                for i in 20000 { bytes[i] = 255 }
                Swag.print(sum(bytes) != 0)
            }

            func show()
            {
                var a: Around
                Swag.print(a.head, a.inner.first, a.inner.small.a, a.inner.small.b, a.inner.last, a.tail, sum(a.inner.bytes))
                var z: Zeros
                Swag.print(z.count, sum(z.bytes))
            }

            #main
            {
                dirty()
                show()
            }
            """
    expectOutput(source, "true11370-213000")
}

#test
{
    // A default value that code asks for as a whole, and one that the program changes only in part.
    let source =
        """
            struct Large { first: s32 = 3, bytes: [8192] u8, last: s64 = 5 }
            var g: Large
            const C = Large{first: 9}
            func make()->Large => Large{last: 6}
            #main
            {
                let a = make()
                var b = Large{first: 1}
                b = Large{}
                Swag.print(a.first, a.last, b.first, b.last, g.first, g.last, C.first, C.last)
            }
            """
    expectOutput(source, "36353595")
}

#test
{
    // Arrays filled by a loop: small elements, large ones, and a count that leaves a rest.
    let source =
        """
            struct Pair { a: s32 = 1, b: s32 = 2 }
            struct Odd { a: s16 = 1, b: s16 = 2, c: s16 = 3 }
            struct Large { first: s32 = 3, bytes: [8192] u8, last: s64 = 5 }
            struct Holder { pairs: [2000] Pair, odds: [1001] Odd, large: [3] Large, end: s32 = 8 }

            func show(h: *const Holder)
            {
                var p, o, l = 0_s64
                for ref x in h.pairs { p += x.a * 10 + x.b }
                for ref x in h.odds { o += x.a * 100 + x.b * 10 + x.c }
                for ref x in h.large { l += x.first * 10 + x.last + x.bytes[0] + x.bytes[8191] }
                Swag.print(p, "/", o, "/", l, "/", h.end)
            }

            #main
            {
                var h: Holder
                show(ref h)
                var pairs: [1234] Pair
                Swag.print("/", pairs[0].b, pairs[1233].a, pairs[1233].b)
            }
            """
    expectOutput(source, "24000/123123/105/8/212")
}

#test
{
    // A union, and the function that gives its default value to a struct known by its type information only.
    let source =
        """
            struct Both { x: union { bytes: [8192] u8, value: s32 }, y: s32 = 4 }
            struct Large { bytes: [8192] u8, y: s32 = 5 }
            #main
            {
                var b: Both
                var l: Large
                l.bytes[8191] = 1
                l.y = 2
                let large = cast(*const Swag.TypeInfoStruct, #typeof(Large))
                large.opInit!(ref l)
                Swag.print(b.y, b.x.value, l.y, l.bytes[8191])
            }
            """
    expectOutput(source, "4050")
}
