#global #[Swag.StrictSafety]
using Core

// Ranges of bytes and atomic operations of the language.

// Moves ranges of every size, with every overlap, to compare with a copy made apart.
#test
{
    let source =
        """
            func check(size, from, target: u64)->bool
            {
                var bytes, wanted: [400] u8
                for i in bytes.count { bytes[i] = cast(u8, (i * 37 + 11) & 0xFF) }
                for i in bytes.count { wanted[i] = bytes[i] }
                for i in size { wanted[target + i] = bytes[from + i] }
                Swag.memmove(ref bytes[target], ref bytes[from], size)
                for i in bytes.count { if bytes[i] != wanted[i] { return false } }
                return true
            }
            func fill(size: u64)->bool
            {
                var bytes: [400] u8
                Swag.memset(ref bytes[3], 0xC5, size)
                for i in cast(u32, bytes.count) { if bytes[i] != (i >= 3 and i < 3 + size ? 0xC5_u8 : 0) { return false } }
                return true
            }
            func copy(size: u64)->bool
            {
                var bytes, others: [400] u8
                for i in bytes.count { bytes[i] = cast(u8, i & 0x7F) }
                Swag.memcpy(ref others[5], ref bytes[2], size)
                for i in cast(u32, others.count) { if others[i] != (i >= 5 and i < 5 + size ? cast(u8, (i - 3) & 0x7F) : 0) { return false } }
                return true
            }
            #main
            {
                var bad = 0
                for size in [0_u64, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 18, 31, 32, 33, 49, 63, 64, 65, 96, 127, 128, 129, 159, 160, 255, 300]
                {
                    for shift in [0_u64, 1, 3, 8, 15, 16, 17, 33, 70]
                    {
                        if not check(size, 5, 5 + shift) { bad += 1 }
                        if not check(size, 5 + shift, 5) { bad += 1 }
                    }
                    if not fill(size) { bad += 1 }
                    if not copy(size) { bad += 1 }
                }
                Swag.print(bad)
            }
            """
    expectOutput(source, "0")
}

// Compares ranges that differ at every place, whose sign follows the first difference.
#test
{
    let source =
        """
            #main
            {
                var bad = 0
                for size in 162_u64
                {
                    var a, b: [164] u8
                    for i in a.count { a[i] = 0x80
                        b[i] = 0x80 }
                    if Swag.memcmp(ref a[1], ref b[1], size) != 0 { bad += 1 }
                    for at in size
                    {
                        b[1 + at] = 0xFF
                        if at + 1 < size { b[2 + at] = 0 }
                        let first  = Swag.memcmp(ref a[1], ref b[1], size)
                        let second = Swag.memcmp(ref b[1], ref a[1], size)
                        if first >= 0 or second <= 0 { bad += 1 }
                        if Swag.memcmp(ref a[1], ref b[1], size) == 0 { bad += 1 }
                        if 0 == (Swag.memcmp(ref b[1], ref a[1], size)) { bad += 1 }
                        if Swag.memcmp(ref a[1], ref b[1], size) != first { bad += 1 }
                        if (Swag.memcmp(ref a[1], ref b[1], size) - first) != 0 { bad += 1 }
                        b[1 + at] = 0x80
                        if at + 1 < size { b[2 + at] = 0x80 }
                    }
                }
                Swag.print(bad)
            }
            """
    expectOutput(source, "0")
}

// Only a comparison that needs the order calls the routine that finds the first difference.
#test
{
    let source =
        """
            func same(a, b: *u8, n: u64)->bool => (Swag.memcmp(a, b, n)) == 0
            func other(a, b: *u8, n: u64)->bool => 0 != Swag.memcmp(a, b, n)
            func less(a, b: *u8, n: u64)->bool => Swag.memcmp(a, b, n) < 0
            func shifted(a, b: *u8, n: u64)->bool => Swag.memcmp(a, b, n) + 2 == 0
            """
    let file = SourceFile.fromText("test.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    let program = lowerSources([LoweringSource{ref file, ref unit}])
    Swag.require(program.errorCount == 0 and verifyModule(ref program.module).isValid())
    var checked: u32
    for ref function, i in program.module.functions
    {
        let equality = function.name == "same" or function.name == "other"
        if equality or function.name == "less" or function.name == "shifted"
        {
            checked += 1
            Swag.require(countOf(ref program.module, cast(u32, i), .MemEqual) == (equality ? 1 : 0))
            Swag.require(countOf(ref program.module, cast(u32, i), .Call) == (equality ? 0 : 1))
        }
    }

    Swag.require(checked == 4)
}

// A wrapper may return zero for empty input and delegate the order to the byte comparison.
// Only a caller that tests for zero can skip the search for the first differing byte.
#test
{
    let source =
        """
            #[Swag.Inline]
            func order(a, b: *u8, n: u64)->s32
            {
                if n == 0 { return 0 }
                return Swag.memcmp(a, b, n)
            }

            func same(a, b: *u8, n: u64)->bool => order(a, b, n) == 0
            func other(a, b: *u8, n: u64)->bool => 0 != order(a, b, n)
            func shifted(a, b: *u8, n: u64)->bool => order(a, b, n) == 3
            func both(a, b: *u8, n: u64)->s32
            {
                let value = order(a, b, n)
                return value == 0 ? 99 : value
            }

            #main
            {
                var a, b: [129] u8
                a[127] = 3
                b[128] = 5
                for n in [0_u64, 127, 128, 129]
                {
                    Swag.print(same(ref a[0], ref b[0], n), other(ref a[0], ref b[0], n),
                               shifted(ref a[0], ref b[0], n), both(ref b[0], ref a[0], n), " ")
                }
            }
            """
    expectOutput(source, "truefalsefalse99 truefalsefalse99 falsetruetrue-3 falsetruetrue-3 ")

    let file = SourceFile.fromText("test.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    var program = lowerSources([LoweringSource{ref file, ref unit}])
    Swag.require(program.errorCount == 0)
    optimizeModule(ref program.module)
    Swag.require(verifyModule(ref program.module).isValid())
    var checked: u32
    for ref function, i in program.module.functions where function.name == "same" or function.name == "other"
    {
        checked += 1
        Swag.require(countOf(ref program.module, cast(u32, i), .MemEqual) == 1)
        Swag.require(countOf(ref program.module, cast(u32, i), .Call) == 0)
        Swag.require(countOf(ref program.module, cast(u32, i), .Load) == 0)
    }

    Swag.require(checked == 2)
}

// Gives what was there, for each size and sign, and accepts that nothing reads it.
#test
{
    let source =
        """
            func run!{T}(first, second: T)
            {
                var a: T = first
                Swag.atomicAdd(ref a, second)
                Swag.print(a == first + #wrap second, " ")
                Swag.print(Swag.atomicExchange(ref a, first) == first + #wrap second, " ")
                Swag.print(Swag.atomicAnd(ref a, second) == first, a == first & second, " ")
                Swag.print(Swag.atomicOr(ref a, first) == first & second, a == first, " ")
                Swag.print(Swag.atomicXor(ref a, second) == first, a == first ^ second, " ")
                Swag.print(Swag.atomicCompareExchange(ref a, first, second) == first ^ second, a == first ^ second, " ")
                Swag.print(Swag.atomicCompareExchange(ref a, first ^ second, second) == first ^ second, a == second, " ")
                Swag.atomicStore(ref a, first)
                Swag.print(Swag.atomicLoad(ref a) == first, "/")
            }
            #main
            {
                run!{u8}(0xF3, 0x35)
                run!{s8}(-100, -90)
                run!{u16}(0xFFF0, 0x1234)
                run!{s16}(-30000, -30000)
                run!{u32}(0xFFFF_FFF0, 0x1234_5678)
                run!{s32}(-5, 7)
                run!{u64}(0xFFFF_FFFF_FFFF_FFF0, 0x1234_5678_9ABC_DEF0)
                run!{s64}(-5, 7)
                var number = 5
                Swag.prefetch(ref number)
                Swag.prefetch(null)
            }
            """
    const Line = "true true truetrue truetrue truetrue truetrue truetrue true/"
    var expected: String
    for _ in 8
    {
        expected += Line
    }

    expectOutput(source, expected)
}

// Refuses what cannot be changed.
#test
{
    let source =
        """
            #main
            {
                let a = 1
                discard Swag.atomicAdd(ref a, 1)
            }
            """
    let expected =
        """
            4:18 sema_err_no_overload_match: no overload of 'Swag.atomicAdd' accepts the supplied arguments
            4:18 sema_note_operand_has_type: operand has type '*const s32'
            """
    expectMessages(source, expected)
}

// An address without a type can be the one of a slice.
#test
{
    let source =
        """
            #[Swag.NoInline]
            func sizeOf(address: maybe *const void)->u64
            {
                let view = cast(maybe [..] const u8, address)
                return view == null ? 99 : view.count
            }
            #main { let a = [1_u8, 2, 3]
                let s: [..] const u8 = a
                Swag.print(sizeOf(ref s)) }
            """
    expectOutput(source, "3")
}

// The fields of a struct received by value, and what they show, are only read.
#test
{
    let source =
        """
            struct Item
            {
                v: s32
            }
            struct Group
            {
                y: [..] s32
                p: *Item
            }
            func write(group: Group)
            {
                group.y[0] = 5
                group.p.v = 5
            }
            func allowed(group: Group, slice: [..] s32, item: *Item, shown: *const Group)
            {
                slice[0] = 1
                item.v = 1
                shown.y[0] = 1
                let copy = group
                copy.y[0] = 1
                deref group.p = Item{2}
            }
            #main
            {
                var a: [1] s32
                var item: Item
                var group = Group{a, ref item}
                write(group)
                allowed(group, a, ref item, ref group)
            }
            """
    let expected =
        """
            12:5 sema_err_assign_to_const: cannot modify read-only parameter 'group' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value
            13:5 sema_err_assign_to_const: cannot modify read-only parameter 'group' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value
            """
    expectMessages(source, expected)
}

// Nothing names the storage of an array literal, so a slice of it is read-only.
#test
{
    let source =
        """
            func write(items: [..] s32)
            {
                items[0] = 5
            }
            #main
            {
                var x = 3
                let read: [..] const s32 = [x, 2]
                var kept = [x, 2]
                write(kept)
                write([x, read[0]])
            }
            """
    let expected =
        """11:11 sema_err_cannot_cast_const: cannot cast from '[2] s32' to '[..] s32', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

// `with` opens no way to write what a struct received by value shows.
#test
{
    let source =
        """
            struct Item
            {
                v: s32
            }
            struct Group
            {
                y: [..] s32
                p: *Item
            }
            func write(group: Group)
            {
                with group
                {
                    .y[0] = 5
                }

                with group.p
                {
                    .v = 5
                }
            }
            func allowed(group: *Group)
            {
                with group.p
                {
                    .v = 5
                }
            }
            #main
            {
                var a: [1] s32
                var item: Item
                var group = Group{a, ref item}
                write(group)
                allowed(ref group)
            }
            """
    let expected =
        """
            14:9 sema_err_assign_to_const: cannot modify read-only parameter 'group' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value
            19:9 sema_err_assign_to_const: cannot modify read-only parameter 'group' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value
            """
    expectMessages(source, expected)
}

// A struct without a field has a place too.
#test
{
    let source =
        """
            struct E {}
            struct F { a: E, b: s32 }
            #main { Swag.print(#sizeof(E), " ", #sizeof(F), " ", #offsetof(F.b), " ", #sizeof(#type [3] E), "\\n") }
            """
    expectOutput(source, "1 8 4 3\n")
}

#test
{
    // A pointer to one value can give a slice, which has the count that the range tells.
    let source =
        """
            struct Pair { a: s32 }
            #main { var list = [10, 20, 30]
             let p = ref list[1]
             let s = p[0 to 1]
             #assert(#typeof(s) == #type [..] s32)
             s[0] = 5
             var pairs: [2] Pair = [{1}, {2}]
             let q = ref pairs[0]
             Swag.print(list[1], " ", s.count, " ", s[1], " ", q[1 until 2][0].a) }
            """
    expectOutput(source, "5 2 30 2")
}

#test
{
    // The slice keeps whether the value can change, and its range can start at the pointer.
    let source =
        """
            #main { var arr = [10, 20, 30, 40]
             let p = ref arr[2]
             Swag.print(#typeof(p), " ", #typeof(ref arr[1]), " ", #typeof(p[0 to 1])) }
            """
    expectOutput(source, "*s32 *s32 [..] s32")
}

#test
{
    let source =
        """
            #main { let arr = [10, 20, 30, 40]
             let p = ref arr[2]
             let q = p[0 until 2]
             Swag.print(q.count, #typeof(q)) }
            """
    expectOutput(source, "2[..] const s32")
}

#test
{
    let source =
        """
            #main { let arr = [10, 20, 30, 40]
             let p = ref arr[2]
             let q = p[to 2]
             Swag.print(q.count, #typeof(q)) }
            """
    expectOutput(source, "3[..] const s32")
}

// Values whose default is made of zeros are cleared at once, whatever their number, and the others one by one.
#test
{
    let source =
        """
            struct Zeros { a: u8, b: u16, c: [3] u8 }
            struct Others { a: u8, b: u16 = 0x1234 }
            #[Swag.NoInline] func clear(place: [*] u8, count: u64) { Swag.init(place, count) }
            #[Swag.NoInline] func clearZeros(place: [*] Zeros, count: u64) { Swag.init(place, count) }
            #[Swag.NoInline] func clearOthers(place: [*] Others, count: u64) { Swag.init(place, count) }
            #main
            {
                var bad = 0
                for count in 70_u64
                {
                    var bytes: [80] u8
                    Swag.memset(ref bytes[0], 7, 80)
                    clear(ref bytes[1], count)
                    for i in cast(u32, bytes.count) { if bytes[i] != (i >= 1 and i < 1 + count ? 0_u8 : 7) { bad += 1 } }

                    var zeros: [80] Zeros
                    Swag.memset(ref zeros[0], 7, #sizeof(zeros))
                    clearZeros(ref zeros[1], count)
                    for i in cast(u32, zeros.count) { if zeros[i].c[2] != (i >= 1 and i < 1 + count ? 0_u8 : 7) { bad += 1 } }

                    var others: [80] Others
                    Swag.memset(ref others[0], 7, #sizeof(others))
                    clearOthers(ref others[1], count)
                    for i in cast(u32, others.count) { if others[i].b != (i >= 1 and i < 1 + count ? 0x1234_u16 : 0x0707) { bad += 1 } }
                }
                Swag.print(bad)
            }
            """
    expectOutput(source, "0")

    // Only the last function goes through its values.
    let file = SourceFile.fromText("test.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    let program = lowerSources([LoweringSource{ref file, ref unit}])
    var found   = 0_u32
    for ref function in program.module.functions where function.name == "clear" or function.name == "clearZeros" or function.name == "clearOthers"
    {
        var calls = 0_u32
        for ref inst in function.code where inst.op == .Call and program.module.functions[inst.a].name == "Swag.memory.fill"
        {
            calls += 1
        }

        found += 1
        Swag.require(calls == (function.name == "clearOthers" ? 0_u32 : 1), function.name)
    }

    Swag.require(found == 3)
}
