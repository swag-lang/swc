#global private
#global if #os == Swag.TargetOs.Linux

using Core

private const ThreadText = #raw """
        #[Swag.CallingConvention(.C)]
        {
            alias Start = func(*void)->maybe *void
            alias Order = func(*const void, *const void)->s32
        }

        #[Swag.Foreign("libc.so.6", callconv: .C)]
        {
            func pthread_create(thread: *u64, attributes: maybe *void, start: Start, value: *void)->s32;
            func pthread_join(thread: u64, result: maybe *void)->s32;
            func qsort(base: *void, count, size: u64, order: Order);
        }
"""

// The interpreter has one thread, and so do the evaluations at compile time, whose changes the program does
// not see.
#test
{
    expectOutput(#raw """
        struct Point { x: u64 = 11, y: u64 = 22 }
        tls var counter = 41_u64
        tls var zero:  u64
        tls var point: Point
        tls var wide:  #simd [8] s32

        func read()->u64 { counter += 1; return counter }
        const Early = #run read()

        #main
        {
            let place = ref counter
            deref place += 5
            point.x += zero
            wide[7] = 9
            wide = wide + wide
            Swag.print(Early, " ", counter, " ", point.x + point.y, " ", wide[7], wide[0], "\n")
        }""", "42 46 33 180\n")
}

// Each thread starts from the initial values. The functions of the program also run on these threads while
// the main one runs, and the system can call them again inside of such a call.
#test
{
    var source: String = ThreadText
    source += #raw """
        tls var mine = 5_u64
        var total: u64

        #[Swag.CallingConvention(.C)]
        func order(a, b: *const void)->s32
        {
            mine += 1
            return deref cast(*const s32, a) - deref cast(*const s32, b)
        }

        #[Swag.NoInline]
        func deep(n: u64)->u64 { return n == 0 ? 0_u64 : deep(n - 1) + 1 }

        #[Swag.CallingConvention(.C)]
        func work(value: *void)->maybe *void
        {
            for round in 20_u64
            {
                var list: [64] s32
                for i in 64 { list[i] = cast(s32, (i * 37 + round * 11) & 63) }
                qsort(ref list, 64, 4, ref order)
                for i in 63 { if list[i] > list[i + 1] { return null } }
                discard Swag.atomicAdd(ref total, deep(200))
            }

            deref cast(*u64, value) = mine
            return null
        }

        #main
        {
            var threads, results: [16] u64
            for i in 16 { Swag.require(pthread_create(ref threads[i], null, ref work, ref results[i]) == 0) }
            var list: [64] s32
            for i in 64 { list[i] = cast(s32, (i * 37) & 63) }
            for 50 { qsort(ref list, 64, 4, ref order) }
            var same = 0
            for i in 16 { discard pthread_join(threads[i], null) }
            for i in 16 { if results[i] == results[0] and results[0] > 5 { same += 1 } }
            Swag.print(total, " ", same, " ", list[63], "\n")
        }"""
    expectCompiledOutput(source, "64000 16 63\n")
}

// A thread that stops ends its call, and the program is reported as stopped, also when several do at once.
#test
{
    var source: String = ThreadText
    source += #raw """
        #[Swag.CallingConvention(.C)]
        func work(value: *void)->maybe *void
        {
            Swag.require(deref cast(*u64, value) == 0)
            return null
        }

        #main
        {
            var threads: [16] u64
            var value = 1_u64
            for i in 16 { Swag.require(pthread_create(ref threads[i], null, ref work, ref value) == 0) }
            for i in 16 { discard pthread_join(threads[i], null) }
        }"""
    expectCompiledTrap(source, .Assert)
}

#test
{
    let source =
        """struct Owned { value: u64 }
           impl Owned { mtd opDrop() { .value = 0 } }
           struct Held { tls value: u32 }
           tls var owned: [2] Owned
           func f() { tls var value: u32; discard value }
           #main { }"""
    let expected =
        """3:15 sema_err_tls_not_global: 'tls' can only qualify a global variable; [help] move the declaration to global storage, or remove 'tls'
           4:9 sema_err_tls_global_with_drop: 'tls' does not accept type '[2] Owned', because its per-thread copy is released without running 'opDrop'; [help] store a type with no drop lifecycle, and manage the resource explicitly
           5:12 sema_err_tls_not_global: 'tls' can only qualify a global variable; [help] move the declaration to global storage, or remove 'tls'"""
    expectMessages(source, expected)
}
