#global #[Swag.StrictSafety]
using Core

// Checks the values that hold a part of an address, the constants that an evaluation allocates, and the array literals
// whose elements have different types.

const Allocation =
    """
        func alloc(size: u64)->[*] void
        {
            var request: Swag.AllocatorRequest
            request.size = size
            Swag.getContext().allocator!.alloc(ref request)
            return unwrap request.address
        }
        struct Node { value: s32, next: maybe *Node }

        """

// A field of a union replaces bytes of an address: the others are the ones of the address.
#test
{
    let source =
        """
            const Text = "target"
            union U { whole: u64, pointer: [*] const u8 = Text.buffer, byte: u8 = 0x55 }
            union V { whole: u64, low: u32, pointer: [*] const u8 = Text.buffer }
            union W { pointer: [*] const u8 = Text.buffer, byte: u8 = 0x55, whole: u64 = 67 }
            #[Swag.NoInline]
            func address()->u64 => cast(u64, Text.buffer)
            const Byte = U{}.byte
            const Full: V = {}
            #main
            {
                var local: U
                let same  = U{}
                let low   = V{low: 0x1234_5678}
                let whole = W{}
                Swag.print(local.whole == (address() & ~0xFF_u64 | 0x55), local.whole == same.whole, " ")
                Swag.print(low.whole == (address() & ~0xFFFF_FFFF_u64 | 0x1234_5678), whole.whole, " ")
                Swag.print(Byte, Full.pointer == Text.buffer)
            }
            """
    expectOutput(source, "truetrue true67 85true")
}

// The bytes that are left are not known at compile time: neither a constant nor a global can hold them.
#test
{
    let source =
        """
            const Text = "target"
            union U { whole: u64, pointer: [*] const u8 = Text.buffer, byte: u8 = 0x55 }
            struct Holder { count: s32, item: U }
            const A = U{}
            const B: [2] U = [{whole: 1}, {}]
            const C: [..] const U = [{}]
            const D = U{}.whole
            var e: Holder
            var f = U{}
            #main
            {
                const G: U = {}
                global h: U
            }
            """

    var expected: String
    for item in [["4:11", "U"], ["5:18", "[2] U"], ["6:25", "[..] const U"], ["7:15", "u64"], ["8:5", "Holder"], ["9:9", "U"], ["12:18", "U"], ["13:15", "U"]]
    {
        expected.appendFormat("% sema_err_expr_not_const: a value of type '%' that is known at compile time cannot hold only a part of an address; [help] replace the whole address, or use a local variable\n", item[0], item[1])
    }

    expectMessages(source, expected.toString())
}

// A number made from an address is not a constant, except one that the program corrects when it is loaded.
#test
{
    let source =
        """
            const Text = "target"
            union U { whole: u64, low: u32, pointer: [*] const u8 = Text.buffer }
            struct Item { count: u64 }
            const Whole: U = {}
            const Alone = cast(u64, Text.buffer)
            const Rest = Alone % 1
            const IsThere = Whole.whole != 0
            const Infinity = [0x7FF0_0000_0000_0000_u64]
            #[Swag.NoInline]
            func address()->u64 => cast(u64, Text.buffer)
            #main { Swag.print(Alone == address(), Whole.whole == address(), Rest, IsThere, " ", Infinity[0]) }
            """
    expectOutput(source, "truetrue0true 9218868437227405312")

    let wrong =
        """
            const Text = "target"
            union U { whole: u64, low: u32, pointer: [*] const u8 = Text.buffer }
            struct Item { count: u64 }
            const Whole: U = {}
            func make()->Item { var local = 1
                return Item{cast(u64, ref local)} }
            const A = Whole.whole
            const B = cast(u64, Text.buffer) + 1
            const C = #run make()
            var d = Whole.whole
            const E = Whole.low
            #main { }
            """

    var expected: String
    for place in ["7:11", "8:11", "9:16", "10:9"]
    {
        expected.appendFormat("% sema_err_expr_not_const: expression needs a compile-time value, but its result is a number made from an address, which is only known when the program runs\n", place)
    }

    expected.append("11:17 sema_err_expr_not_const: a value of type 'u32' that is known at compile time cannot hold only a part of an address; [help] replace the whole address, or use a local variable\n")
    expectMessages(wrong, expected.toString())
}

// Neither is what an evaluation computes from the digits of an address, which another memory would change.
#test
{
    let start =
        """
            const Text = "target"
            const Alone = cast(u64, Text.buffer)
            union U { whole: u64, low: u32, pointer: [*] const u8 = Text.buffer }
            struct Item { isSet: bool, low: u16, text: string }
            func readLow()->u32 { var both: U
                return both.low }

            """

    // The digits do not count here.
    var source = String.from(start)
    source.append("""
        const A = Alone % 16
        const B = Alone == 0
        const C = cast(u64, Text.buffer + 2) - Alone
        const D = Item{Alone != 0, 3, "abc"}
        const E = #run { var pair: [2] u8
            return cast(u64, ref pair[1]) - cast(u64, ref pair[0]) }
        #main { Swag.print(A < 16, B, C, D.isSet, D.low, D.text, E) }
        """)
    expectOutput(source.toString(), "truefalse2true3abc1")

    var wrong = String.from(start)
    wrong.append("""
        const A = Alone >> 4
        const B = cast(u64, "abc".buffer) >> 4
        const C = #run readLow()
        const D = [Alone * 2]
        const E = Item{true, cast #wrap (u16, Alone >> 6), "a"}
        const F = cast(f64, Alone)
        #main { }
        """)

    var expected: String
    for place in ["7:11", "8:11", "9:16", "10:11", "11:11", "12:11"]
    {
        expected.appendFormat("% sema_err_expr_not_const: expression needs a compile-time value, but its result is a number made from an address, which is only known when the program runs\n", place)
    }

    expectMessages(wrong.toString(), expected.toString())
}

// A number that is an address of the evaluation by chance is a constant, unlike the bytes of an address.
//
// The table has numbers near every place where a system without random addresses puts the memory of the evaluation.
#test
{
    let source =
        """
            func build()->[20480] u64
            {
                var table: [20480] u64
                for i in 20480 { table[i] = cast(u64, i) << 16 }
                return table
            }
            const Table = #run build()
            #main { Swag.print(Table[3], " ", Table[20479]) }
            """
    expectOutput(source, "196608 1342111744")

    let wrong =
        """
            func read()->u64
            {
                var local = 1_u64
                var place = ref local
                return deref cast(*const u64, ref place)
            }
            const A = #run read()
            const B = #run { var both = [read(), 5]
                return both }
            #main { }
            """

    var expected: String
    for place in ["7:16", "8:11"]
    {
        expected.appendFormat("% sema_err_expr_not_const: expression needs a compile-time value, but its result is a number made from an address, which is only known when the program runs\n", place)
    }

    expectMessages(wrong, expected.toString())
}

// What a `#run` returns is copied with what it points to, once each.
#test
{
    var source = String.from(Allocation)
    source.append("""
        func make()->*Node
        {
        let first  = cast(*Node, alloc(#sizeof(Node)))
        let second = cast(*Node, alloc(#sizeof(Node)))
        first.value  = 1
        first.next   = second
        second.value = 2
        second.next  = first
        return first
        }
        const Loop = #run make()
        #main { Swag.print(Loop.value, Loop.next!.value, Loop.next!.next == Loop) }
        """)
    expectOutput(source.toString(), "12true")
}

// A block pointer gives the whole allocation, small or large, and what is before it too.
#test
{
    var source = String.from(Allocation)
    source.append("""
        func make(count, start: u64)->[*] s32
        {
        let block = cast([*] s32, alloc(count * 4))
        for i in count { block[i] = cast(s32, i) }
        return block + start
        }
        const Small = #run make(20, 5)
        const Large = #run make(50000, 40000)
        #main
        {
        Swag.print(Small[0], " ", Small[14], " ", (Small - 5)[2], " ")
        Swag.print(Large[0], " ", Large[9999], " ", (Large - 40000)[3])
        }
        """)
    expectOutput(source.toString(), "5 19 2 40000 49999 3")
}

// Each element of an array literal keeps its type when they have none together, and a constant tells which one.
#test
{
    let source =
        """
            #main
            {
                let x      = 3
                let values = [[10], [20, 30]]
                let mixed  = [1, "a"]
                let deep   = [[[1]], [[x, 3], [4]]]
                Swag.print(values[1, 0], values[1][1], values.count, values[1].count, " ")
                Swag.print(mixed[1], deep[1, 0, 1], deep[1][1][0])
            }
            """
    expectOutput(source, "203022 a34")
}

#test
{
    expectMessages("#main { let v = [[10], [20, 30]]\n    Swag.print(v[2, 0]) }", "2:18 sema_err_index_out_of_range: index 2 is out of range for a sequence of size 2")
    expectMessages("#main { let v = [[10], [20, 30]]\n    var i = 1\n    i += 0\n    Swag.print(v[i][0]) }", "4:18 sema_err_expr_not_const: expression needs a compile-time value")
}

// Each value evaluation can read its own writes, and the next evaluation starts with the original storage.
#test
{
    let source =
        """
            var count: s32
            var text = ""
            func next()->s32 { count += 1
                return count }
            func write()->string { text = "abc"
                return text }
            func twice!{T}()->s32 => #run next()
            const A = #run next()
            const B = #run next() + A * 10
            const C = #run write()
            #main
            {
                Swag.print(A, " ", B, " ", C, " ")
                let values = [#run next(), 5]
                Swag.print(twice!{s32}() + twice!{u8}(), " ", values[0], " ", count, "[", text, "]")
            }
            """
    expectOutput(source, "1 11 abc 2 1 0[]")
}

// A constant without a type has 128 bits, and fits its type at the end.
#test
{
    let source =
        """
            #main
            {
                let byte: u8 = (1 << 70) >> 65
                Swag.print((1 << 100) >> 98, 5 >> 100, -1 >> 100, (-1 << 80) >> 79, byte, " ")
                Swag.print(18446744073709551616 / 4294967296, " ", (18446744073709551615 + 1) == 18446744073709551616, " ")
                Swag.print((1 << 64) - 1, " ", 0xFFFF_FFFF_FFFF_FFFF & -1, " ", ~0xFFFF_FFFF_FFFF_FFFF == 0, " ")
                Swag.print(((1 << 70) | 1) > 5, (1 << 70) / 3 % 10, cast(bool, 1 << 64), cast(f64, 1 << 70) == 2.0 * (1 << 69))
            }
            """
    expectOutput(source, "40-1-232 4294967296 true 18446744073709551615 18446744073709551615 false true1truetrue")
}

#test
{
    expectMessages("const A = 1 << 70", "1:11 sema_err_literal_too_big: literal '1180591620717411303424' overflows all native types")
    expectMessages("const A: u64 = 1 << 64", "1:16 sema_err_literal_overflow: literal '18446744073709551616' overflows type 'u64'")
    expectMessages("const A: s64 = 1 << 63", "1:16 sema_err_literal_overflow: literal '9223372036854775808' overflows type 's64'")
    expectMessages("const A = 1 << 127", "1:11 safety_err_integer_overflow: integer overflow")
}
