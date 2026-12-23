#global private

using Core

// A `...` takes what a pointer that cannot write points at, and any other pointer as it is.
#test
{
    expectOutput("""
        struct Point { x: s32 }

        impl Point
        {
            mtd const tell() => say(me)
        }

        func say(args: ...)
        {
            for a in args
            {
                Swag.print(Swag.kindOf(a).fullname, ", ")
            }
        }

        #main
        {
            let a = 5
            var b = 6
            let p: Point
            let q = ref a
            let r = ref q
            let n: maybe *const s32 = b == 6 ? q : null
            say(q, ref a, ref b, ref p, r, cast(*const void, q), n)
            if n != null
            {
                say(n)
            }

            p.tell()
            Swag.print(q, cast(*const void, q))
        }
        """,
                 "s32, s32, *s32, Point, *const s32, void, maybe *const s32, s32, *const Point, 5?")
}

// The bits of a literal go past those of a signed number.
#test
{
    expectOutput("""
        #main
        {
            let a: u64 = 1 << 63
            let b: u64 = 1 << 63 | 1
            let c = [0_u64, 3 << 62]
            Swag.print(a, " ", b, " ", c[1], " ", -1 << 63)
        }
        """,
                 "9223372036854775808 9223372036854775809 13835058055282163712 -9223372036854775808")
}
